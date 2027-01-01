# vthread-llm-gateway 部署与运维手册

> 安全约定：严禁在本文记录真实密码、私钥、镜像仓库域名或公网主机 IP。真实值仅保存在部署主机的 `.env` 文件与 GitHub Actions Secrets 中。

## 1. 架构与发布链路

### 1.1 运行时组件

| 组件 | 作用 | 暴露方式 |
| --- | --- | --- |
| `vthread-gateway` | 多协议 LLM 网关 | 仅本机回环：`127.0.0.1:8080`（业务），`127.0.0.1:8081`（Actuator/Prometheus） |
| `vthread-mock-llm` | 可控延迟的 Mock 上游 | 仅 Docker 内部网络：`8090`（接口），`8091`（控制面） |
| `redis` | 限流与 L1 精确缓存 | 仅 Docker 内部网络：`6379` |
| `prometheus` | 指标采集 | 仅 Docker 内部网络（无宿主机端口映射） |
| `grafana` | 可观测监控面板 | 仅本机回环：`127.0.0.1:3000` |
| `clickhouse` | 可选 profile `clickhouse` | 默认不启动（无宿主机端口映射） |

云厂商安全组/防火墙及系统 UFW 仅允许放通 TCP `22`（SSH）、`80`（HTTP）、`443`（HTTPS）。严禁向公网暴露 `8080`、`8081`、`8090`、`8091`、`6379`、`9090`、`3000`。

### 1.2 CI/CD 流水线

```text
Push / Merge 到 main
        │
        ├── CI: ./mvnw -B verify + Docker 构建检查（不推送）
        │
        └── CD: Build & Push（不可变标签：sha-<7位commit>）
                  │  推送 vthread-gateway 与 vthread-mock-llm 到私有镜像仓库
                  ▼
             Deploy & Health Check
                  │  SSH 同步 compose.yaml / Prometheus / Grafana 配置与 deploy-remote.sh
                  │  docker login → docker compose pull → up -d --remove-orphans
                  │  轮询 http://127.0.0.1:8081/actuator/health 直到 UP
                  ▼
             健康：写入 .last_good_tag
             失败：自动回滚至上一次 .last_good_tag
```

基础镜像同步链路（推荐国内云主机使用）：

```text
手动 workflow_dispatch: Sync Base Images
Docker Hub → 你的私有镜像仓库（例如阿里云 ACR 个人版 / GHCR）
redis:7.4-alpine / prometheus:v3.2.1 / grafana:11.5.2（+ 可选 clickhouse）
```

优势：

- 云主机在构建与运行期均无需直连 GitHub 或 Docker Hub。
- 应用镜像采用不可变标签 `sha-<7位commit>`，版本可复现、可回滚。
- 基础镜像先落入私有仓库，规避上游网络超时与 tag 漂移。

## 2. 首次部署指南

### 2.1 仓库身份与 Secrets 配置

建议为本仓库单独设置仓级 Git 身份（如你的 GitHub 用户名与 `<id>+<username>@users.noreply.github.com`），避免与全局配置混用。

在 GitHub 仓库的 `Settings → Secrets and variables → Actions` 中配置以下 9 个 Secrets：

| Secret | 说明 | 示例 |
| --- | --- | --- |
| `REGISTRY_HOST` | 镜像仓库域名 | `<registry-host>`（阿里云 ACR 个人版或 `ghcr.io`） |
| `REGISTRY_NAMESPACE` | 镜像命名空间 | `<your-namespace>` |
| `REGISTRY_USERNAME` | 镜像仓库登录用户名 | 独立仓库账号 |
| `REGISTRY_PASSWORD` | 镜像仓库登录密码 / Token | 独立凭据（与云账号密码分离） |
| `DEPLOY_HOST` | 目标 Ubuntu 主机 IP 或域名 | `<deploy-host>` |
| `DEPLOY_PORT` | SSH 端口（可选） | `22` |
| `DEPLOY_USER` | 非 root 部署用户 | `deploy` |
| `DEPLOY_SSH_KEY` | `DEPLOY_USER` 对应的 Ed25519 私钥 | 私钥全文 |
| `DEPLOY_DIR` | 远端 Compose 部署目录 | `/opt/vthread-llm-gateway` |

在 Secrets 尚未配全前，`cd.yml` 会优雅跳过镜像推送与远端部署，并在工作流 Summary 中列出待补全清单。

### 2.2 同步基础镜像（阿里云 ACR / 私有仓库）

1. 手动触发 **Actions → Sync Base Images → Run workflow**（仅在使用 `clickhouse` profile 时勾选 `include_clickhouse`）。
2. 在私有镜像仓库命名空间中确认已出现 `redis:7.4-alpine`、`prometheus:v3.2.1`、`grafana:11.5.2`。
3. 将对应的镜像覆盖项（`REDIS_IMAGE`、`PROMETHEUS_IMAGE`、`GRAFANA_IMAGE`）写入服务器 `.env`。注意 GitHub Actions 会在 Summary 中自动将 Secret 值打码为 `***/***`，属正常安全掩码行为。

> **阿里云 ACR 个人版兼容性说明**：Buildx 默认会附加 OCI provenance/SBOM attestation 清单（`application/vnd.oci.empty.v1+json`），ACR 个人版会以 `denied: unknown manifest class` 拒绝推送。`.github/workflows/cd.yml` 中两个 `docker/build-push-action` 步骤均已显式设置 `provenance: false` 与 `sbom: false`。

### 2.3 目标主机初始化（Ubuntu 24.04 LTS）

- **最低规格**：`2C4G`（推荐 `4C8G`），Ubuntu 24.04 LTS。
- **云防火墙 / 安全组**：仅放行 TCP `22`、`80`、`443`。
- **一键初始化**：以 root 身份上传并执行 `scripts/bootstrap-ubuntu.sh`（通过阿里云 APT 源安装 Docker Engine + Compose 插件、创建加入 `docker` 组的非 root `deploy` 用户、准备 `/opt/vthread-llm-gateway`，并启用仅放行 `22/80/443` 的 UFW）。
- **配置公钥**：将部署 Ed25519 公钥写入 `/home/deploy/.ssh/authorized_keys`（权限 `600`，属主 `deploy:deploy`）。如需更严格的最小权限隔离，建议将 CI 专用部署密钥与个人管理员密钥拆分。
- **SSH 加固**：在新终端确认密钥登录成功后，将 `PermitRootLogin no` 与 `PasswordAuthentication no` 写入 `/etc/ssh/sshd_config.d/00-vthread-hardening.conf`（drop-in 配置可覆盖 Ubuntu 24.04 默认 `cloud-init` 设置），然后执行 `systemctl reload ssh`。
- **环境文件**：基于 `.env.example` 创建 `/opt/vthread-llm-gateway/.env`，填入镜像覆盖地址、Grafana 管理员密码及 JVM 堆限制（权限 `600`，属主 `deploy:deploy`）。

### 2.4 首次完整发布

1. 触发 **Actions → CD → Run workflow**，分支选择 `main`，`rollback_tag` 留空。
2. **Build & Push Images** 执行 `./mvnw -B verify`，构建双 Dockerfile（`linux/amd64`）并推送不可变标签 `sha-<7位commit>`。
3. **Deploy & Health Check** 同步 `compose.yaml`、`docker/prometheus`、`docker/grafana` 与 `scripts/deploy-remote.sh`，拉取新标签并启动容器，轮询 `http://127.0.0.1:8081/actuator/health` 直至返回 `{"status":"UP"}`。
4. 健康检查通过后，当前标签将写入 `/opt/vthread-llm-gateway/.last_good_tag`。

## 3. 日常运维

### 3.1 发布新版本

```powershell
cd <repo-root>
.\mvnw.cmd -B verify
git status
git add .
git commit -m "feat: describe your change"
git push origin main
```

- 推送至 `main` 会自动触发 CI 和 CD。
- 仅修改 `docs/**`、`openspec/**`、`*.md`、`LICENSE` 时，CD 会通过 `paths-ignore` 跳过，CI 仍正常运行。
- 镜像标签为不可变 `sha-<7位commit>`，绝不覆盖历史版本。

### 3.2 手动发布与回滚

- **手动发布**：**Actions → CD → Run workflow**，分支选 `main`，`rollback_tag` 留空。
- **CI/CD 回滚**：**Actions → CD → Run workflow**，`rollback_tag` 填入此前已成功推送的不可变标签（例如 `sha-<上一个7位commit>`）。
- **主机端手动回滚**：

```bash
ssh -i ~/.ssh/<deploy-key> deploy@<DEPLOY_HOST>
cd /opt/vthread-llm-gateway
cat .last_good_tag
IMAGE_TAG=sha-<7位commit> docker compose up -d --remove-orphans
```

- **自动回滚保护**：若 `http://127.0.0.1:8081/actuator/health` 在轮询窗口内未返回 `"status":"UP"`，`scripts/deploy-remote.sh` 会打印近期 `gateway` 日志，尝试恢复 `.last_good_tag` 对应版本并以非零状态退出。

### 3.3 查看状态与日志

```bash
ssh -i ~/.ssh/<deploy-key> deploy@<DEPLOY_HOST>
cd /opt/vthread-llm-gateway

docker compose ps
docker compose logs --tail=100 gateway
docker compose logs -f gateway
docker compose logs --tail=100 mock-llm
curl -fsS http://127.0.0.1:8081/actuator/health
```

### 3.4 通过 SSH 隧道访问网关与 Grafana

所有服务均仅绑定本机回环地址。请使用 SSH 本地端口转发访问，切勿将端口暴露到公网：

```powershell
# Grafana → 浏览器打开 http://127.0.0.1:3000
ssh -N -i "$env:USERPROFILE\.ssh\<deploy-key>" -L 3000:127.0.0.1:3000 deploy@<DEPLOY_HOST>

# Gateway → 请求 http://127.0.0.1:8080
ssh -N -i "$env:USERPROFILE\.ssh\<deploy-key>" -L 8080:127.0.0.1:8080 deploy@<DEPLOY_HOST>
```

Grafana 登录凭据（`GRAFANA_ADMIN_USER` / `GRAFANA_ADMIN_PASSWORD`）位于 `/opt/vthread-llm-gateway/.env`。

### 3.5 修改主机配置（`.env`）

CD 会同步 `compose.yaml`、`docker/prometheus`、`docker/grafana` 和 `scripts/deploy-remote.sh`，但**不会覆盖** `/opt/vthread-llm-gateway/.env`。

在同时运行 5 个容器的 `2C4G` 主机上，建议在 `.env` 中显式限制 Java 堆内存上限：

```dotenv
GATEWAY_JAVA_OPTS=-Xms256m -Xmx768m
MOCK_JAVA_OPTS=-Xms128m -Xmx384m
```

更新 `.env` 后（保持权限 `600`）：

```powershell
scp -i "$env:USERPROFILE\.ssh\<deploy-key>" `
  <repo-root>\.env `
  deploy@<DEPLOY_HOST>:/opt/vthread-llm-gateway/.env
```

```bash
cd /opt/vthread-llm-gateway
docker compose up -d --remove-orphans
```

### 3.6 刷新基础镜像

1. 手动触发 **Actions → Sync Base Images → Run workflow**。
2. 在服务器上拉取新 digest 并重建受影响容器：

```bash
cd /opt/vthread-llm-gateway
docker compose pull redis prometheus grafana
docker compose up -d --remove-orphans
```

### 3.7 密钥与密码轮换

| 凭据 | 轮换步骤 |
| --- | --- |
| 镜像仓库密码 | 在镜像仓库控制台重置密码 → 更新 GitHub Secret `REGISTRY_PASSWORD` |
| Git SSH 密钥 | 新生成 Ed25519 密钥对 → 公钥添加到 GitHub → 验证推送 → 删除旧公钥 |
| 部署 SSH 密钥 | 新生成 Ed25519 密钥对 → 公钥追加到 `/home/deploy/.ssh/authorized_keys` → 更新 `DEPLOY_SSH_KEY` → 跑通 CD → 删除旧公钥 |
| Grafana 密码 | 修改 `.env` 中的 `GRAFANA_ADMIN_PASSWORD` → `docker compose up -d grafana` |
| 云账号 | 开启 MFA；严禁在仓库中存放云厂商 AccessKey |

### 3.8 主机维护与磁盘清理

系统包升级与防火墙审计请使用具备 sudo 权限的管理员账号执行（不要使用仅负责 Docker 的 `deploy` 账号）：

```bash
ssh -i ~/.ssh/<admin-key> <admin-user>@<DEPLOY_HOST>
sudo apt update && sudo apt upgrade -y
sudo ufw status verbose
sudo systemctl status docker
df -h
free -m
```

每次健康部署成功后，`scripts/deploy-remote.sh` 会自动执行 `docker image prune -f`。日常可定期通过 `docker system df` 查看磁盘占用。若 `2C4G` 内存长期紧张或出现 OOM Kill，请按 3.5 节收紧堆内存或升级至 `4C8G`。

### 3.9 备份与恢复

- `redis` 在 M0 无状态验证阶段默认关闭持久化（`--appendonly no --save ""`）。
- `prometheus` 与 `grafana` 的数据存储在 Docker 命名卷（`prometheus-data`、`grafana-data`）中。如需长期保留历史指标，可通过云主机快照或卷归档方式备份。
- 请在 Git 之外离线妥善备份 `.env` 与 SSH 密钥。

## 4. 迁移与重建清单

1. 准备新的 Ubuntu 24.04 LTS 主机（最低 `2C4G`，推荐 `4C8G`）；安全组/防火墙仅放行 TCP `22`、`80`、`443`。
2. 生成并绑定新的 SSH 密钥用于主机管理。
3. 以 root 身份上传并执行 `scripts/bootstrap-ubuntu.sh`。
4. 将 CI 部署公钥写入 `/home/deploy/.ssh/authorized_keys`，验证 `deploy` 登录与 `docker version`。
5. 将 `.env` 上传至 `/opt/vthread-llm-gateway/.env`（权限 `600`）。
6. 更新 GitHub Secrets：`DEPLOY_HOST`、`DEPLOY_PORT`、`DEPLOY_USER`、`DEPLOY_SSH_KEY`、`DEPLOY_DIR`。
7. 触发 **Actions → CD → Run workflow**，确认 `8081/actuator/health` 返回 `UP` 且写入 `.last_good_tag`。

## 5. 故障排查

| 现象 | 可能原因与处理 |
| --- | --- |
| CI 报错 `wget: Failed to fetch ...apache-maven-3.9.9-bin.zip` | GitHub Runner 访问 Maven Central 瞬时抖动；重跑工作流即可。 |
| CD 在 `Check registry configuration` 后直接跳过 | 至少缺少一个 `REGISTRY_*` Secret。 |
| CD 在 `Check deployment target configuration` 后跳过部署 | 至少缺少一个 `DEPLOY_*` Secret（`DEPLOY_PORT` 默认 `22`）。 |
| 推送报错 `denied: unknown manifest class for application/vnd.oci.empty.v1+json` | 镜像仓库（如阿里云 ACR 个人版）不支持 Buildx OCI provenance 清单；保持 `cd.yml` 中 `provenance: false` 与 `sbom: false`。 |
| SSH 报错 `Permission denied (publickey)` | `DEPLOY_SSH_KEY`、`/home/deploy/.ssh/authorized_keys`、`DEPLOY_USER` 或 `DEPLOY_PORT` 不匹配。 |
| SSH 连接超时 | 检查云安全组与 UFW 是否放行 TCP `22`，并核实主机 IP 与运行状态。 |
| 拉取镜像报错 `unauthorized` / `denied` | 镜像仓库密码已重置但未同步更新 `REGISTRY_PASSWORD`，或命名空间/仓库名不一致。 |
| 健康检查失败并自动回滚 | 查看 CD 日志及 `docker compose logs gateway`；重点排查 OOM、启动异常或 `.env` 配置错误。 |
| Actions Summary 显示 `***/***` | GitHub 对 Secret 的正常掩码；请在服务器 `.env` 中核实真实值。 |
| 公网 IP 无法访问网关或 Grafana | 符合设计：服务仅绑定 `127.0.0.1`，请通过 SSH 隧道访问。 |

## 6. 常用命令速查

```powershell
# 本地仓库检查
cd <repo-root>
git status
git log --oneline -5
git remote -v

# SSH 隧道
ssh -N -i "$env:USERPROFILE\.ssh\<deploy-key>" -L 3000:127.0.0.1:3000 deploy@<DEPLOY_HOST>
ssh -N -i "$env:USERPROFILE\.ssh\<deploy-key>" -L 8080:127.0.0.1:8080 deploy@<DEPLOY_HOST>
```

```bash
# 部署主机常用操作
cd /opt/vthread-llm-gateway
docker compose ps
docker compose logs --tail=100 gateway
docker compose logs --tail=100 prometheus
curl -fsS http://127.0.0.1:8081/actuator/health
cat .last_good_tag

# 重启或手动回滚
docker compose up -d --remove-orphans
IMAGE_TAG=sha-<7位commit> docker compose up -d --remove-orphans

# 检查防火墙与监听端口
sudo ufw status verbose
sudo ss -tlnp | grep -E ':(22|80|443|8080|8081|3000)\b'
```

---

维护原则：**代码进 Git，配置留 `.env`，密钥进 Secrets，公网仅开 `22/80/443`。**
