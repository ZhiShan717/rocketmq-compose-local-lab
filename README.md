# RocketMQ 本地部署作业

使用 Docker Compose 部署 NameServer、Broker 和 Dashboard。配置采用官方镜像 `apache/rocketmq:5.3.2` 与 `apacherocketmq/rocketmq-dashboard:2.0.1`，固定版本以便复现。Compose 项目名为 `rocketmq-lab-20261128`。

## 文件与提交内容

- `docker-compose.yml`：三个服务、JVM 参数、端口、独立网络和命名卷。
- `broker.conf`：Broker 注册地址、角色、NameServer 和存储目录。
- `截图/`：实际部署验证与 Dashboard 页面截图，随配置提交 Git。
- `scripts/`：Windows / WSL 启动辅助脚本，具体用法见脚本说明。

Git 仓库：[rocketmq-compose-local-lab](https://github.com/ZhiShan717/rocketmq-compose-local-lab)。

## 网络与 brokerIP1

| 服务 | 容器地址 | 容器端口 | 宿主机映射 |
| --- | --- | --- | --- |
| NameServer（`namesrv`） | `172.30.82.11` | `9876` | 无 |
| Broker（`broker`） | `172.30.82.12` | `10911` | 无 |
| Dashboard（`dashboard`） | `172.30.82.13` | `8080` | `127.0.0.1:18080` |

三个服务处于专用 bridge 网络 `172.30.82.0/24`。`brokerIP1=172.30.82.12` 是 Broker 向 NameServer 注册、由 Dashboard 获取并连接的地址，与 Compose 为 Broker 分配的静态地址完全一致。NameServer 地址为服务名 `namesrv:9876`。

本配置的消息管理客户端运行在同一 Compose 网络中。宿主机浏览器只访问 Dashboard HTTP 页面，Dashboard 后端负责连接 Broker。宿主机生产者或消费者不能直接把上述容器地址当成通用可达地址；若以后需要宿主机或其他机器直接收发消息，应重新选择所有相关客户端都可达的 Broker IP，并配套发布所需端口，再修改 `brokerIP1`。只映射端口但仍注册不可达 IP 不能解决客户端连接问题。

本次部署前已核对现有 Docker 网络与 WSL 网段，所选子网无重叠。在其他机器复现时应再次检查；如需换子网，必须同步修改 Compose 地址和 `broker.conf` 中的 `brokerIP1`。

## Broker 配置与存储

集群名为 `LocalRocketMQCluster`，Broker 名为 `broker-a`，`brokerId=0`，角色为 `ASYNC_MASTER`，使用 `ASYNC_FLUSH`。这是单 Broker 本地实验配置，没有从节点。`autoCreateTopicEnable=true` 用于实验便利。

Compose 将 `./broker.conf` 只读挂载到 `/home/rocketmq/rocketmq-5.3.2/conf/broker.conf`，启动命令通过 `mqbroker -c` 显式加载该文件。文件必须可被镜像内的运行用户读取；在 Linux 中可设置 `chmod 644 broker.conf`。

命名卷分别保存 NameServer 日志、Broker 日志和 Broker 存储：

| Compose 卷 | 容器目录 | 内容 |
| --- | --- | --- |
| `namesrv-logs` | `/home/rocketmq/logs` | NameServer 应用日志 |
| `broker-logs` | `/home/rocketmq/logs` | Broker 应用日志 |
| `broker-store` | `/home/rocketmq/store` | CommitLog、ConsumeQueue 等消息存储 |

NameServer 和 Broker 的启动包装先以 root 将各自卷的挂载根目录属主设置为 UID/GID 3000，再通过镜像内的 setpriv 切换到 RocketMQ 用户运行原启动命令。这使首次创建的空命名卷可以直接写入；Java 服务仍以 RocketMQ 用户运行。Dashboard 沿用镜像用户。RocketMQ 启动脚本产生的 GC 日志可能位于容器的 `/dev/shm`，上表持久化的是应用日志与消息存储。

NameServer 最大堆为 256 MiB，Broker 为 512 MiB，Dashboard 为 256 MiB。RocketMQ 同时显式缩小 `-Xmn`，避免启动脚本默认的新生代大小与小堆冲突；Broker 的直接内存上限为 128 MiB。Compose 的容器内存上限额外预留了 JVM 非堆开销，分别为 512 MiB、1 GiB、512 MiB。这些参数用于轻量实验。

## 启动与注册验证

在本目录、已启动的 Docker Engine / Docker Compose 环境中执行。Windows 通过 WSL 使用原生 Docker Engine 时，还应使用 `scripts/` 中提供的启动辅助，保持相应 WSL 实例运行。

Windows 在项目目录通过以下入口启动。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Start-RocketMQ.ps1
```

启动脚本会建立本项目独立的隐藏 WSL 保活进程，再启动三个 Compose 服务。重复执行会复用已核验的保活进程，运行状态保存在已被 Git 忽略的 `.runtime/`。需要暂停部署时执行以下命令，它会停止服务和本项目保活进程，并保留容器、命名卷及消息数据。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Stop-RocketMQ.ps1
```

```bash
docker compose config --quiet
docker compose pull
docker compose up -d
docker compose ps
docker compose logs --tail=80 namesrv broker dashboard
```

`depends_on` 控制容器启动顺序，不表示服务已完成就绪。首次启动需要等待 Broker 完成注册及 Dashboard HTTP 服务就绪；Broker 会向 NameServer 定期报告，Dashboard 也会重新查询路由。

通过 Broker 容器内的官方管理工具验证注册与连接，避免依赖宿主机直连容器地址。5.3.2 的 `mqadmin` 调用 `tools.sh`，该脚本默认使用 1 GiB 堆且不读取 `JAVA_OPT_EXT`；下面直接运行相同的官方管理工具主类，显式设置较小的堆，降低它与 Broker 同时运行时的额外内存需求。

```bash
docker compose exec -T -u 3000 broker \
  java -Xms64m -Xmx128m -XX:MaxDirectMemorySize=32m \
  -cp '/home/rocketmq/rocketmq-5.3.2/conf:/home/rocketmq/rocketmq-5.3.2/lib/*' \
  org.apache.rocketmq.tools.command.MQAdminStartup clusterList -n namesrv:9876

docker compose exec -T -u 3000 broker \
  java -Xms64m -Xmx128m -XX:MaxDirectMemorySize=32m \
  -cp '/home/rocketmq/rocketmq-5.3.2/conf:/home/rocketmq/rocketmq-5.3.2/lib/*' \
  org.apache.rocketmq.tools.command.MQAdminStartup \
  brokerStatus -n namesrv:9876 -b 172.30.82.12:10911
```

`clusterList` 中应出现 `LocalRocketMQCluster`、`broker-a`、Broker ID `0` 与 `172.30.82.12:10911`。`brokerStatus` 用于进一步确认该注册地址对应的 Broker 可被容器内客户端访问；具体值以实际运行输出为准。

## Dashboard 截图

浏览器打开 [本地 Dashboard](http://127.0.0.1:18080/#/cluster)，进入集群（Cluster）页面并选择 `LocalRocketMQCluster`。Dashboard 使用 Compose 中配置的 NameServer `namesrv:9876`；必要时等待或刷新，确认上述 Broker、ID 和注册地址。截图保留浏览器地址及实际 Broker 行，便于核对本次本地部署。

将真实窗口截图保存到 `截图/` 并和配置一同提交 Git。截图中的实际 IP 应与 `broker.conf` 一致。

```bash
git add docker-compose.yml broker.conf README.md .gitignore scripts 截图
git commit -m "Deploy local RocketMQ with registered broker and dashboard evidence"
git push -u origin main
```

## 停止与保留数据

完成作业后保留本项目服务与消息卷，供继续打开 Dashboard 核验。需要暂停时使用 `docker compose stop`，恢复用 `docker compose start`。`docker compose down` 会删除容器和网络，但默认保留命名卷；删除卷会同时删除其中的消息存储和日志，因此复现及日常停止不使用 `down -v`。

## 官方参考

- [RocketMQ 官方 Docker Compose 快速开始（5.3.2 示例）](https://rocketmq.apache.org/docs/quickStart/03quickstartWithDockercompose/)
- [Apache Dashboard 官方归档 README（Docker 镜像与 JAVA_OPTS）](https://github.com/apache/rocketmq-dashboard/blob/master_archive/README.md)
- [Dashboard 官方镜像 2.0.1 标签](https://hub.docker.com/r/apacherocketmq/rocketmq-dashboard/tags?name=2.0.1)
- [RocketMQ 5.3.2 Broker 启动脚本](https://github.com/apache/rocketmq/blob/rocketmq-all-5.3.2/distribution/bin/runbroker.sh)
- [RocketMQ 5.3.2 NameServer 启动脚本](https://github.com/apache/rocketmq/blob/rocketmq-all-5.3.2/distribution/bin/runserver.sh)
- [RocketMQ 5.3.2 管理工具 JVM 脚本](https://github.com/apache/rocketmq/blob/rocketmq-all-5.3.2/distribution/bin/tools.sh)
