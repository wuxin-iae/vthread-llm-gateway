# vthread-llm-gateway 部署与运维手册

> 生成日期：2027-01-01  
> 仓库：<https://github.com/wuxin-iae/vthread-llm-gateway>  
> 目标主机：腾讯云轻量应用服务器（北京，2C4G / 60GB SSD / 5Mbps，Ubuntu 24.04 LTS）  
> 安全约定：本文不记录密码、私钥或真实公网 IP；真实值在本地 `.env` 与 GitHub Secrets 中。

## 1. 架构与发布链路

### 1.1 运行时组件

| 组件 | 作用 | 暴露方式 |
| --- | --- | --- |
| `vthread-gateway` | 多协议 LLM 网关 | 仅本机 `127.0.0.1:8080`；管理端口 `127.0.0.1:8081` |
| `vthread-mock-llm` | 可控延迟的 mock 上游 | 仅 Docker 内部网络，端口 `8090` / 管理 `8091` |
| `redis` | 限流与缓存 | 仅 Docker 内部网络 `6379` |
| `prometheus` | 指标采集 | 仅 Docker 内部网络 / 无公网端口 |
| `grafana` | 监控面板 | 仅本机 `127.0.0.1:3000` |
| `clickhouse` | 可选 profile `clickhouse` | 默认不启动 |

只有 SSH(22)、HTTP(80)、HTTPS(443) 在腾讯云防火墙和 UFW 上放通；80/443 预留给后续反向代理，目前没有公网 Web 服务。

### 1.2 CI/CD 流程

```text
开发者 push / merge 到 main
        │
        ├── CI: ./mvnw -B verify + Docker 构建检查（不推送）
        │
        └── CD: Build & Push（sha-<7位commit> 标签）
                  │  推送 vthread-gateway / vthread-mock-llm 到阿里云 ACR
                  ▼
             Deploy & Health Check
                  │  SSH 同步 compose.yaml / Prometheus / Grafana 配置
                  │  docker login → docker compose pull → up -d
                  │  curl 127.0.0.1:8081/actuator/health 直到 UP
                  ▼
             成功：写入 .last_good_tag
             失败：自动回到上一次健康标签
```

基础镜像链路：

```text
手动 workflow_dispatch: Sync Base Images
Docker Hub → 阿里云 ACR 个人版（华东1·杭州）私有仓库
redis:7.4-alpine / prometheus:v3.2.1 / grafana:11.5.2
```

这样做的意义：

- 国内服务器不必直连 Docker Hub；运行期只从 ACR 拉取。
- 应用镜像使用不可变标签 `sha-xxxxxxxx`，可复现、可回滚。
- 基础镜像进入私有仓库，避免上游 tag 漂移和网络波动。

## 2. 已完成的操作记录与每一步的意义

### 第 1 步：GitHub 仓库、身份与首次提交

| 操作 | 意义 |
| --- | --- |
| 创建 GitHub 空仓库 `vthread-llm-gateway` | 建立唯一的代码与 CI/CD 事实源 |
| 设置仓库级 `user.name` / `user.email` 为 GitHub 用户名与 noreply 邮箱 | 提交归属清晰，且不暴露 QQ 邮箱 |
| 新生成 Ed25519 密钥 `~/.ssh/id_ed25519_github` 并加入 GitHub | 只让本机用 SSH 推送，不依赖密码/PAT |
| `git add .` + 首次提交 `bba72fd` | 形成可部署的 M0 基线（41 个文件） |
| 配置 `origin` 为 SSH 地址并推送 `main` | 触发首次 CI / CD；后续 `git push` 即发布 |

> 说明：`core.sshCommand` 是仓库级配置，指定 Windows 自带 OpenSSH 与该私钥；仓库外仓库不受影响。

### 第 2 步：阿里云 ACR 个人版与基础镜像同步

| 操作 | 意义 |
| --- | --- |
| 开通 ACR 个人版（华东1·杭州） | 免费额度足够 M0；与未来阿里云 ECS 同地域时拉取更快 |
| 创建命名空间 `vthread-gw` | 镜像仓库隔离；`REGISTRY_NAMESPACE` 使用该值 |
| 设置独立的 Registry 固定密码 | 与阿里云账号密码分离；只用于 `docker login` |
| 写入 4 个 GitHub Secrets：`REGISTRY_HOST`、`REGISTRY_NAMESPACE`、`REGISTRY_USERNAME`、`REGISTRY_PASSWORD` | Actions 在构建、推送、登录时使用；明文不出现在仓库 |
| 手动运行 `Sync Base Images` workflow | 把 Redis / Prometheus / Grafana 基础镜像同步到 ACR，避免国内机器访问 Docker Hub |
| 在 ACR 仓库列表确认 3 个镜像 | 验证同步真的成功，而非只看 workflow 绿灯 |

**踩坑记录**

- CI 第一次失败原因是 GitHub Runner 下载 Maven Wrapper（`repo.maven.apache.org`）时 `wget` 失败，不是代码错误；点击 **Re-run all jobs** 后第 2 次全部通过。
- `Sync Base Images` 的 Actions Summary 会把 `REGISTRY_HOST` / `REGISTRY_NAMESPACE` 自动打码成 `***/***`，这是 GitHub Secrets 的正常掩码行为，不是同步失败。真实覆盖值已由已知的 Registry 信息写入服务器 `.env`。
- CD #2（手动触发，commit `bba72fd`）在推送 `vthread-gateway` 时被 ACR 个人版拒绝：`denied: unknown manifest class for application/vnd.oci.empty.v1+json`。原因是 Buildx 默认附加的 OCI provenance/attestation 清单不被 ACR 个人版接受。已在 commit `3560d32` 给 `.github/workflows/cd.yml` 的两个 `docker/build-push-action` 步骤增加 `provenance: false` 和 `sbom: false`；push 后 CI #2 通过，CD #3 端到端成功。

### 第 3 步：云主机准备与重装

| 操作 | 意义 |
| --- | --- |
| 把原有腾讯云轻量服务器从 CentOS 7.6 重装为 Ubuntu 24.04 LTS | 项目 bootstrap 脚本基于 Ubuntu APT；CentOS 7 已 EOL；重装后保留原 IP 与套餐 |
| 重装选择“无需备份，直接重装” | 用户已确认系统盘无重要数据，避免额外快照费用 |
| 新生成部署密钥 `~/.ssh/id_ed25519_vthread_deploy` | 与 GitHub 推送密钥分离；同时供本机运维与 CI 部署使用 |
| 把公钥导入腾讯云为 `vthread_deploy`，重装时绑定 | 实例初始只允许公钥登录，默认用户名 `ubuntu` |
| 腾讯云防火墙从 12 条规则精简为仅 TCP 22 / 80 / 443 | 移除旧实例遗留的 8091、3389、9090、8081、8899、13306、9000、ICMP 暴露；最小攻击面 |
| 上传并执行 `scripts/bootstrap-ubuntu.sh` | 一键安装 Docker Engine + Compose v2、创建 `deploy`、准备部署目录、启用 UFW |
| 把部署公钥加入 `/home/deploy/.ssh/authorized_keys` | `deploy` 用户可以免密 SSH；CD 使用该用户 |
| 写入 `/opt/vthread-llm-gateway/.env`（权限 `600`） | 应用与监控的运行配置；镜像覆盖让服务器只访问 ACR |
| SSH 加固：`PermitRootLogin no`、`PasswordAuthentication no` | 根用户与密码登录关闭，只允许公钥；放在 `sshd_config.d/00-vthread-hardening.conf` 以覆盖 cloud-init 设置 |

**重装后状态**

- OS：Ubuntu 24.04 LTS（Ubuntu Server 24.04 LTS 64bit）
- 实例规格：2C4G，60GB SSD，5Mbps，到期时间：2027-09-03 22:11:02（以控制台为准）
- 实例内用户：`ubuntu`（可免密 sudo）、`deploy`（在 docker 组，不能免密 sudo，CD 只需要 docker）
- Docker：29.x；Docker Compose：v5.x
- 部署目录：`/opt/vthread-llm-gateway`，属主 `deploy:deploy`
- UFW：默认拒绝入站，仅放行 22/80/443
- 腾讯云防火墙：仅 22/80/443

**为什么本机与 CI 共用一把 `deploy` 私钥？** 这是当前最小化配置的取舍，便于首次跑通。若后续要更细的权限隔离，建议拆成“本机运维密钥”和“GitHub Actions 专用密钥”，再分别更新 GitHub Secret 与服务器 `authorized_keys`。

### 第 4 步：补齐 GitHub 部署 Secrets

| Secret | 含义 | 当前值（不落库） |
| --- | --- | --- |
| `DEPLOY_HOST` | 云主机公网 IP / 域名 | 真实值见 GitHub Secrets / 本地记录 |
| `DEPLOY_PORT` | SSH 端口 | `22` |
| `DEPLOY_USER` | 远程部署用户 | `deploy` |
| `DEPLOY_SSH_KEY` | `deploy` 对应的 Ed25519 私钥全文 | 保存在 GitHub Secrets，本地对应 `~/.ssh/id_ed25519_vthread_deploy` |
| `DEPLOY_DIR` | 远程部署目录 | `/opt/vthread-llm-gateway` |

加上之前的 4 个 Registry Secrets，共 9 个仓库级 Actions Secrets。

### 第 5 步：首次完整 CD（手动触发）

`Actions → CD → Run workflow → main → Run workflow`。可选参数 `rollback_tag` 留空表示正常构建。

CD 依次执行：

1. **Build & Push Images**：Maven Verify → 登录 ACR → 构建并推送 `vthread-gateway:sha-<7位>` 和 `vthread-mock-llm:sha-<7位>`。
2. **Deploy & Health Check (Auto-Rollback)**：通过 SSH 同步 `compose.yaml`、Prometheus/Grafana 配置与 `scripts/deploy-remote.sh`；在服务器上登录 ACR、拉取新标签、`docker compose up -d`；轮询 `http://127.0.0.1:8081/actuator/health` 直到 `UP`。
3. 成功写入 `/opt/vthread-llm-gateway/.last_good_tag`；失败时读取该文件自动回到上一个健康标签。

> 首次 CD（push 触发）在 Registry Secrets 未配置时就跑了，所以构建与部署被设计性跳过；补齐 Secrets 后的手动 CD 才是第一次真正的端到端发布。

**实际发布结果（CD #3，commit `3560d32`）**

- Build & Push Images：success（Maven Verify、gateway、mock-llm 全部成功）
- Deploy & Health Check (Auto-Rollback)：success
- 服务器 `.last_good_tag`：`sha-3560d32`
- 5 个容器运行中：`gateway`（healthy）、`mock-llm`（healthy）、`redis`（healthy）、`prometheus`、`grafana`
- `curl http://127.0.0.1:8081/actuator/health` 返回 `{"status":"UP","groups":["liveness","readiness"]}`

## 3. 当前状态速查

| 项目 | 值 |
| --- | --- |
| 仓库 / 分支 | `wuxin-iae/vthread-llm-gateway` / `main` |
| 提交记录 | 首次提交 `bba72fd`；ACR 兼容修复 `3560d32` |
| 最近工作流 | CI #2 success；CD #3 success；Sync Base Images #1 success |
| 当前线上 tag | `sha-3560d32`（服务器 `/opt/vthread-llm-gateway/.last_good_tag`） |
| 容器镜像来源 | 阿里云 ACR 个人版，命名空间 `vthread-gw`；真实域名见 `REGISTRY_HOST` |
| 基础镜像 | `redis:7.4-alpine`、`prometheus:v3.2.1`、`grafana:11.5.2`（均走 ACR 私有仓库） |
| 应用镜像 | `vthread-gateway:sha-<7位commit>`、`vthread-mock-llm:sha-<7位commit>`；当前为 `sha-3560d32` |
| 运行状态 | 5 个容器运行中；gateway / mock-llm / redis 均 healthy |
| 部署用户 | `deploy`（SSH 仅公钥） |
| 部署目录 | `/opt/vthread-llm-gateway` |
| 本地部署配置 | `D:\vthread-llm-gateway\.env`（已 gitignore） |
| 本机部署私钥 | `C:\Users\Administrator\.ssh\id_ed25519_vthread_deploy` |
| Grafana 管理员密码 | 仅记录在服务器 `.env` 和本地 `.env`，不在本文 |

## 4. 日常维护

### 4.1 发布新版本

```powershell
cd D:\vthread-llm-gateway
git status
git add .
git commit -m "feat: describe your change"
git push origin main
```

- push 到 `main` 会自动触发 CI 和 CD；在 GitHub 的 **Actions** 页看结果。
- CD 会构建新镜像、推送，再远程拉取启动；所有镜像标签都是 `sha-<7位commit>`，不会覆盖旧标签。
- 只改 `docs/**`、`openspec/**`、`*.md`、`LICENSE` 时，CD 会被 `paths-ignore` 跳过；CI 仍会运行。
- 本地提交前建议先跑 `.\mvnw.cmd -B verify`，避免把编译/测试问题推到 CI。

### 4.2 手动发布 / 回滚

- 手动发布：`Actions → CD → Run workflow`，分支选 `main`，`rollback_tag` 留空。
- 回滚到旧版本：`Actions → CD → Run workflow`，`rollback_tag` 填一个曾经推送过的完整不可变 tag，例如 `sha-bba72fd`。回滚流程同样会走 SSH 同步配置、拉取、健康检查。
- 也可以在服务器上手工回滚：

```bash
ssh -i ~/.ssh/id_ed25519_vthread_deploy deploy@<DEPLOY_HOST>
cd /opt/vthread-llm-gateway
cat .last_good_tag
IMAGE_TAG=sha-<7位> docker compose up -d --remove-orphans
```

- 自动回滚保护：新版本健康检查失败时，`deploy-remote.sh` 会尝试用 `.last_good_tag` 启动上一版本；若没有可用历史标签，则保留失败状态并退出，需看日志。

### 4.3 查看服务状态与日志

```bash
ssh -i ~/.ssh/id_ed25519_vthread_deploy deploy@<DEPLOY_HOST>
cd /opt/vthread-llm-gateway

docker compose ps
docker compose logs --tail=100 gateway
docker compose logs -f gateway
docker compose logs --tail=100 mock-llm
curl -fsS http://127.0.0.1:8081/actuator/health
```

也可以在 GitHub Actions 中查看 CD 每一步的输出；部署失败时日志末尾会打印 `docker compose logs --tail=60 gateway`。

### 4.4 访问网关与 Grafana（SSH 隧道）

服务只监听本机回环地址，**不要把 8080 / 8081 / 3000 开放到公网**。在本机建隧道：

```powershell
# Grafana → 浏览器打开 http://127.0.0.1:3000
ssh -N -i "$env:USERPROFILE\.ssh\id_ed25519_vthread_deploy" -L 3000:127.0.0.1:3000 deploy@<DEPLOY_HOST>

# 网关 → 浏览器/curl 访问 http://127.0.0.1:8080
ssh -N -i "$env:USERPROFILE\.ssh\id_ed25519_vthread_deploy" -L 8080:127.0.0.1:8080 deploy@<DEPLOY_HOST>
```

Grafana 用户名/密码在服务器的 `/opt/vthread-llm-gateway/.env`（`GRAFANA_ADMIN_USER` / `GRAFANA_ADMIN_PASSWORD`）。

### 4.5 修改服务器配置（`.env`）

CD 会同步 `compose.yaml`、`docker/prometheus`、`docker/grafana` 和 `scripts/deploy-remote.sh`，但**不会覆盖** `/opt/vthread-llm-gateway/.env`。

修改流程：

1. 编辑本地 `D:\vthread-llm-gateway\.env`（或直接在服务器上编辑）。
2. 上传到服务器：

```powershell
scp -i "$env:USERPROFILE\.ssh\id_ed25519_vthread_deploy" `
  D:\vthread-llm-gateway\.env `
  deploy@<DEPLOY_HOST>:/opt/vthread-llm-gateway/.env
```

3. 在服务器上让配置生效：

```bash
cd /opt/vthread-llm-gateway
docker compose up -d --remove-orphans
```

- 单纯改 Grafana 密码、JVM 参数或镜像覆盖时，通常只需重启受影响服务：`docker compose up -d grafana` 或 `docker compose up -d gateway`。
- `.env` 权限保持 `600`，属主 `deploy:deploy`。
- 不要把 `.env` 提交到 Git；`.gitignore` 已忽略它。

### 4.6 重新同步基础镜像

基础镜像上游更新或 ACR 中镜像丢失时：

1. GitHub → **Actions** → **Sync Base Images** → **Run workflow**。
2. 成功后，到服务器拉取新镜像并重启：

```bash
cd /opt/vthread-llm-gateway
docker compose pull redis prometheus grafana
docker compose up -d --remove-orphans
```

> 由于 tag 不变（如 `redis:7.4-alpine`），需要显式 `docker compose pull` 才会拿到新的 digest。

### 4.7 密钥与密码轮换

| 项目 | 轮换方法 |
| --- | --- |
| ACR 固定密码 | 阿里云 ACR 控制台 → 访问凭证 → 设置/重置固定密码；同时更新 GitHub Secret `REGISTRY_PASSWORD` |
| GitHub 推送密钥 | 本机重新生成 Ed25519 → GitHub Settings → SSH and GPG keys 添加新公钥 → 推代码验证 → 删除旧公钥 |
| 部署密钥 | 重新生成密钥对 → 把新公钥追加到服务器 `/home/deploy/.ssh/authorized_keys` → 更新 GitHub Secret `DEPLOY_SSH_KEY` → 触发一次 CD 验证 → 删除旧公钥 |
| Grafana 密码 | 修改本地/服务器 `.env` 的 `GRAFANA_ADMIN_PASSWORD` → `docker compose up -d grafana` |
| 阿里云账号 | 开启 MFA；本项目不在仓库保存任何阿里云 AccessKey |

### 4.8 主机维护

- 用 `ubuntu` 用户做系统维护（可以免密 sudo）：

```bash
ssh -i ~/.ssh/id_ed25519_vthread_deploy ubuntu@<DEPLOY_HOST>
sudo apt update && sudo apt upgrade -y
sudo ufw status verbose
sudo systemctl status docker
df -h
free -m
```

- `deploy` 用户属于 sudo 组但没有设置密码，不能免密 sudo；不需要给它设置密码，系统维护走 `ubuntu` 用户即可。
- 内核升级后如需重启：`sudo reboot`。Docker 服务已设为开机启动，容器会自动恢复。
- 2C4G 是项目最低配置。若 `free -m` 长期吃紧或网关被 OOM Kill，建议升级到 4C8G 或给 JVM 加 `GATEWAY_JAVA_OPTS` 限制堆内存。
- 腾讯云防火墙只保留 22/80/443；UFW 也只放行这三个端口。不要在控制台重新打开 8080/8081/8090/8091/6379/9090/3000。
- 实例到期时间：**2027-09-03**。请在到期前续费；当前未启用自动续费。

### 4.9 磁盘与镜像清理

CD 部署成功后会执行 `docker image prune -f`。日常可检查：

```bash
docker system df
docker image prune -f
docker compose logs --tail=50
```

如果日志长期增长，可给 compose 增加 logging 大小限制，或在服务器层面配置 logrotate。

### 4.10 备份与恢复

- 当前网关不保存业务数据库；Redis 配置为不持久化（`--appendonly no --save ""`），重启即清空，适合当前 M0 阶段。
- Grafana / Prometheus 数据保存在 Docker named volumes（`grafana-data`、`prometheus-data`）。需要保留监控数据时，在腾讯云控制台为实例创建快照（系统盘），或手工备份 volume。
- 在本机妥善保存 `.env` 与部署私钥；丢失私钥可以在服务器上追加新的公钥恢复访问（需要控制台/ubuntu 登录能力）。
- 迁移服务器或重建时，按第 5 节清单操作。

## 5. 迁移到新主机 / 重建清单

1. 购买或准备 Ubuntu 24.04 LTS 主机（最低 2C4G，建议 4C8G），安全组/防火墙只开 22/80/443。
2. 生成新的部署密钥对，把公钥导入云厂商控制台并绑定实例。
3. 上传并运行 bootstrap 脚本：

```powershell
scp -i "$env:USERPROFILE\.ssh\id_ed25519_vthread_deploy" `
  D:\vthread-llm-gateway\scripts\bootstrap-ubuntu.sh `
  ubuntu@<NEW_HOST>:/home/ubuntu/bootstrap-ubuntu.sh

ssh -i "$env:USERPROFILE\.ssh\id_ed25519_vthread_deploy" ubuntu@<NEW_HOST> `
  "sudo bash /home/ubuntu/bootstrap-ubuntu.sh"
```

4. 把部署公钥写入 `/home/deploy/.ssh/authorized_keys`，验证 `deploy` 登录和 `docker version`。
5. 上传 `.env` 到 `/opt/vthread-llm-gateway/.env`（权限 600）。
6. 更新 GitHub Secrets：`DEPLOY_HOST`、`DEPLOY_PORT`、`DEPLOY_USER`、`DEPLOY_SSH_KEY`、`DEPLOY_DIR`。
7. 触发一次 CD，确认健康检查通过，写入 `.last_good_tag`。

## 6. 故障排查

| 现象 | 可能原因与处理 |
| --- | --- |
| CI `wget: Failed to fetch ...apache-maven-3.9.9-bin.zip` | GitHub Runner 到 Maven 中央仓库网络抖动；先 Re-run all jobs。若反复出现，考虑在 workflow 中改用 Runner 预装的 `mvn` 或配置镜像 |
| CD 的 `Check registry configuration` 后直接跳过 | 4 个 `REGISTRY_*` Secrets 未配全；补齐后重新触发 |
| CD 的 `Check deployment target configuration` 后跳过部署 | 5 个 `DEPLOY_*` Secrets 未配全（`DEPLOY_PORT` 可留空默认 22） |
| CD 推送镜像报错 `denied: unknown manifest class for application/vnd.oci.empty.v1+json` | ACR 个人版不接受 Buildx 默认的 OCI provenance attestation；在 `docker/build-push-action` 设置 `provenance: false`（本项目已修复） |
| SSH `Permission denied (publickey)` | `DEPLOY_SSH_KEY` 与服务器 `/home/deploy/.ssh/authorized_keys` 不匹配；或 `DEPLOY_USER`/端口错误 |
| SSH 连接超时 | 确认腾讯云防火墙和 UFW 放行 22；确认实例运行中，IP 正确 |
| ACR 拉取 `unauthorized` / `denied` | Registry 密码已重置但 Secret 未更新；或命名空间/仓库名不一致 |
| 健康检查失败并自动回滚 | 看 CD 日志和 `docker compose logs gateway`；常见为内存不足、应用启动失败、`.env` 配置错误 |
| 服务器 `.env` 不存在 | 由人工维护，CD 不会自动生成；按 `.env.example` + 本手册重建并上传 |
| Actions Summary 出现 `***/***` | GitHub 对 Secrets 的自动打码；不代表镜像地址错误，实际值在 `.env` 中 |
| `deploy` 执行 `sudo` 提示密码 | 符合预期；`deploy` 只用于 Docker/部署。系统管理请用 `ubuntu` 用户 |
| 网站/Grafana 公网打不开 | 设计如此：服务只监听 127.0.0.1，使用 SSH 隧道访问 |

## 7. 常用命令速查

```powershell
# 本机看仓库状态
cd D:\vthread-llm-gateway
git status
git log --oneline -5
git remote -v

# 本机 SSH 登录服务器运维用户
ssh -i "$env:USERPROFILE\.ssh\id_ed25519_vthread_deploy" ubuntu@<DEPLOY_HOST>

# 本机 SSH 登录部署用户
ssh -i "$env:USERPROFILE\.ssh\id_ed25519_vthread_deploy" deploy@<DEPLOY_HOST>

# Grafana 隧道
ssh -N -i "$env:USERPROFILE\.ssh\id_ed25519_vthread_deploy" -L 3000:127.0.0.1:3000 deploy@<DEPLOY_HOST>
```

```bash
# 服务器上
cd /opt/vthread-llm-gateway
docker compose ps
docker compose logs --tail=100 gateway
docker compose logs --tail=100 prometheus
curl -fsS http://127.0.0.1:8081/actuator/health
cat .last_good_tag

# 手动重启全部
docker compose up -d --remove-orphans

# 回滚到某个 tag
IMAGE_TAG=sha-<7位> docker compose up -d --remove-orphans

# 查看防火墙/端口
sudo ufw status verbose
sudo ss -tlnp | grep -E ':(22|80|443|8080|8081|3000)\b'
```

---

维护原则：**代码进 Git，配置留服务器，密钥进 Secrets，公网只开 22/80/443。**
