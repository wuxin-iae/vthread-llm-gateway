# Git 分支与多 Worktree 协作规范

> 适用范围：`vthread-llm-gateway` 的所有代码、文档、构建与部署配置变更。
> 配套工具：[`scripts/worktree.ps1`](../scripts/worktree.ps1)（PowerShell 便捷封装）。脚本只是降低误操作，规范以 Git 原始语义和 CI 门禁为准。

## 1. 核心模型

```text
main          受保护，生产基线；只在 develop 验证通过后由发布 PR 合入；合入即触发 CD
  ▲
  │  发布 PR：develop → main（Merge commit，禁止 Squash / Rebase）
  │
develop       受保护，集成分支；每次合入必须通过 CI；所有开发分支的唯一基线
  ▲
  │  开发 PR：feat/* / fix/* / docs/* / chore/* → develop（Squash merge）
  │
worktree 群   feat/xxx-a    feat/xxx-b    fix/yyy    develop（集成分支专用目录）
              均从最新 origin/develop 创建；各自独立目录、独立 target
```

规则：

1. `main`、`develop` 禁止直接 push，禁止 force-push 和删除。
2. 所有开发分支都从 `git fetch origin --prune` 之后的 `origin/develop` 创建，禁止从 `main` 或过期的本地 `develop` 拉分支。唯一例外是紧急修复：`hotfix/*` 从 `origin/main` 创建。
3. `main` 只接受两种 PR 来源：`develop`（正常发布）或 `hotfix/*`（紧急修复）。CI 的 `Release Source Policy` 检查会强制这一条。
4. `develop` 必须“验证通过”才可发布到 `main`，判定标准见第 5 节。
5. 一个 worktree 一次只承载一个分支、一个任务；`main` 的 worktree 只做发布/回滚相关操作，不在里面写业务代码。

## 2. Worktree 布局与命名

默认布局（脚本按此自动创建；`<repo>` 表示主仓库目录，本机为 `D:\vthread-llm-gateway`）：

| 目录 | 分支 | 用途 |
| --- | --- | --- |
| `<repo>` | `main` | 主 worktree；生产基线、发布与回滚操作 |
| `<repo>-wt\develop` | `develop` | 集成分支；拉取合入结果、做发布前验证、发起发布 PR |
| `<repo>-wt\feat-m1-common-ir` | `feat/m1-common-ir` | 功能开发 |
| `<repo>-wt\fix-limiter-ttl` | `fix/limiter-ttl` | 缺陷修复 |
| `<repo>-wt\hotfix-xxx` | `hotfix/xxx` | 紧急修复，仅基于 `origin/main`，见 5.3 |

- 默认 worktree 根目录是主仓库同级的 `<repo>-wt`，可用环境变量 `VTG_WORKTREE_DIR` 或脚本参数 `-WorktreeRoot` 覆盖。**不要放在仓库目录内**（例如 `.worktrees/`），否则会被 Maven/IDE 扫描，并成为 Git 状态噪声。
- 分支名格式：`<type>/<change-id>-<slug>`，`type ∈ {feat, fix, docs, chore, refactor, test}`。同一个 OpenSpec change 拆成多个并行任务时追加 `-task-XX` 或独立 slug。只使用小写字母、数字和 `-`。
  - 例：`feat/m1-common-ir`、`feat/m1-common-ir-task-02`、`fix/limiter-ttl`。
- 目录名由分支名把 `/` 等非法字符替换为 `-` 得到；分支名本身保持完整（例如分支 `feat/m1-common-ir` 对应目录 `feat-m1-common-ir`）。
- `git worktree` 共享 `.git` 对象库，但每个 worktree 有独立的 `HEAD`、index 和工作文件。`.env`、`.sdd/`、`target/` 等被忽略的文件**不会共享**，每个 worktree 需要各自准备。
- 不要用两个 worktree 检出同一分支（Git 默认拒绝）。不要手工删除 worktree 目录，使用 `git worktree remove` / `prune`。

## 3. 初始化（一次性）

当前仓库只有 `main`。先创建并发布 `develop`：

```powershell
git switch main
git fetch origin --prune
git pull --ff-only origin main
git switch -c develop
git push -u origin develop

git switch main   # 必须让主 worktree 回到 main，否则 develop 已被占用
# 创建 develop 的集成 worktree
git worktree add ../vthread-llm-gateway-wt/develop develop
```

> 如果主 worktree 有未提交改动，先放到功能分支或 stash，不要在 `main` 上夹带改动创建 `develop`。

GitHub 远端设置（不存放在仓库文件中，需要管理员配置）：

- 保护 `main` 与 `develop`：Require a pull request before merging；Block force pushes；Restrict deletions；Require status checks to pass before merging；Require branches to be up to date before merging；Require conversation resolution。
- 对管理员同样生效：启用 `Do not allow bypassing the above settings`（或使用 Repository ruleset 强制执行）；建议开启 `Dismiss stale pull request approvals when new commits are pushed` 与 `Require approval of the most recent reviewable push`。
- `develop` 必选检查：`Build & Verify (JDK 21)`、`Docker Build Check (gateway)`、`Docker Build Check (mock-llm)`。
- `main` 必选检查：上述三项 + `Release Source Policy`；建议至少 1 名审批人，发布 PR 建议 2 名。
- 合并方式约定：开发 PR 用 **Squash and merge**；发布 PR 用 **Create a merge commit**。不要开启 `main` 的 Require linear history（它会阻止 merge commit）；如果开启 `develop` 的 Require linear history，只允许 Squash/Rebase 合并。
- `.github/workflows/ci.yml` 已覆盖 `develop` 和 `main` 的 push / PR；`cd.yml` 仍只在 `main` 上运行。`Release Source Policy` 只对 base 为 `main` 的 PR 生效，因此只需在 `main` 的保护规则中把它设为必需检查；直接 push 到 `main` 应由分支保护拦截。
- 分支保护没有在本地配置生效前，仍按本规范执行，不要依赖“忘记配保护”。

## 4. 日常开发通路

### 4.1 新建一个任务 worktree

```powershell
# 在主仓库或任一 worktree 根目录执行；脚本会自动定位主 worktree
git fetch origin --prune
.\scripts\worktree.ps1 new feat/m1-common-ir
```

> 如果本机 PowerShell 执行策略禁止运行 `.ps1`（`UnauthorizedAccess` / “在此系统上禁止运行脚本”），用
> `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\worktree.ps1 new feat/m1-common-ir` 只对本次进程绕过，
> 或直接使用下方 Git 原生命令；不要为此长期放宽系统执行策略。

等价的原始命令：

```bash
git fetch origin --prune
git worktree add --no-track -b feat/m1-common-ir ../vthread-llm-gateway-wt/feat-m1-common-ir origin/develop
```

- 新建分支时默认基线必须是 `origin/develop`；若本地或远端已有同名分支，脚本会恢复该分支而不是重置它。不要为了省事在旧 worktree 里 `git switch -c` 切到新任务，新任务开新 worktree。
- 脚本行为：本地分支已存在且未被检出时，直接挂载该分支；否则如果远端已有 `origin/<branch>`，基于远端同名分支建本地分支；都不存在时基于 `-Base`（默认 `origin/develop`）新建。未显式传 `-Base` 时不会意外基于 `main`。
- 新分支使用 `--no-track`，不会把 `origin/develop` 设为上游；首次推送用 `git push -u origin <branch>` 建立自己的上游，避免误用 `git push` 指向 `develop`。
- 进入 worktree 后，环境也是该 worktree 自己的：需要 `.env` 时从 `.env.example` 复制一份再改；不要提交，也不要跨 worktree 共用后被误改。
- 当前仓库在 `src/test` 中启动的 Spring 测试使用 `RANDOM_PORT`，不同 worktree 之间并行执行 `verify` 不会抢端口；但运行应用或 compose 时请遵守 6.3。

### 4.2 提交前：本地验证

```powershell
.\mvnw.cmd -B verify
```

- 必须在**最终准备推送的提交**上重新执行，并记录退出码 `0`；禁止拿旧提交或另一个 worktree 的结果复用。
- 核心逻辑 TDD、JFR pinning 验证、handoff 报告等仍按 `AGENTS.md` 与 OpenSpec 任务卡执行。

### 4.3 推送并发起 PR

```powershell
git status
git add <仅本次任务相关文件>
git commit -m "<type>(<scope>): <summary>"
git push -u origin feat/m1-common-ir
```

- 在 GitHub 创建 PR，base 选 `develop`，描述中写清 change-id、任务范围和验证证据（模板见 `.github/pull_request_template.md`）。
- 等待 CI 全部通过并完成评审，然后 **Squash and merge**（一个 change/任务一个提交），合并后删除远端分支。
- 失败的检查不允许通过“跳过”或“重跑到绿再合并”绕过评审；若有新的提交，必须重新满足评审与检查要求。

### 4.4 合并后：同步 develop 与其他 worktree

```powershell
# 1) 更新 develop 集成 worktree（从主 worktree 根目录；本机示例：D:\vthread-llm-gateway-wt\develop）
cd ..\vthread-llm-gateway-wt\develop
git fetch origin --prune
git pull --ff-only origin develop

# 2) 清理已合并的 feature worktree（在任一包含本脚本的 worktree 根目录执行）
.\scripts\worktree.ps1 remove feat/m1-common-ir
git branch -D feat/m1-common-ir   # 仅确认 PR 已合并后执行

# 3) 其他仍在开发的分支，把最新 develop rebase 进来
.\scripts\worktree.ps1 sync feat/m1-common-ir-task-02
```

- Squash 合并后 Git 不会把原分支视为“已合并”，所以清理时用 `git branch -D`；执行前必须确认 PR 已合并。不要对未合并分支使用 `-D`。
- `sync` 的行为：`git fetch` → 检查该 worktree 工作区干净 → 在对应 worktree 里执行 `git rebase origin/develop`。若发生冲突，进入该 worktree 解决后 `git rebase --continue`，重跑 `.\mvnw.cmd -B verify`，再 `git push --force-with-lease`。**只允许对个人开发分支使用 `--force-with-lease`，禁止对 `develop` / `main`。**
- 如果某个开发分支有多人共享（不建议，但可能出现）：不要 rebase 改写公共历史，改为在分支上 `git merge origin/develop`，正常 push，并通知协作者。
- `sync` 仅用于开发分支；`develop`、`main` 只能按第 5 节的 PR 流程更新，`sync` 会拒绝在这两个分支上执行。

## 5. develop 验证与发布 main

### 5.1 “验证通过”的判定（发布门禁）

只有同时满足以下条件，才允许创建并合并 `develop → main` 的发布 PR：

1. **CI 绿灯**：`develop` 当前 HEAD 的 push CI 全部通过：`Build & Verify (JDK 21)` + `Docker Build Check (gateway)` + `Docker Build Check (mock-llm)`。
2. **本地复验**：在 `develop` 集成 worktree 上对**同一提交**（`git rev-parse HEAD`）干净执行 `.\mvnw.cmd -B verify`，退出码 `0`，且验证时间晚于最后一次合入。
3. **行为验收**：该批次变更的 OpenSpec 任务卡/验收标准完成（包括需要的集成测试、mock 场景、基准或 JFR 证据）；handoff 报告与 review 结论齐全；没有 release-blocker 标签或未解决的阻塞评审。
4. **发布证据**：发布 PR 描述中记录 develop SHA、develop 的 CI run 链接、本地验证命令与结果、行为验收结论、审批人；PR 的 diff 只包含预期变更。

> 合并到 `main` 会触发 CD 自动部署（`cd.yml` 监听 `push: main`）。发布 PR 合并即上线，因此以上门禁必须在合并前完成，不能事后补。

### 5.2 发布步骤

```powershell
# 在 develop 集成 worktree
git fetch origin --prune
git pull --ff-only origin develop
git status
git rev-parse HEAD
.\mvnw.cmd -B verify
```

1. 在 GitHub 发起 PR：base = `main`，compare = `develop`，标题形如 `release: promote develop @ <short-sha>`，正文粘贴 5.1 的证据。
2. 等待 `Build & Verify (JDK 21)`、`Docker Build Check (gateway)`、`Docker Build Check (mock-llm)`、`Release Source Policy` 全部通过；完成要求的审批。
3. 选择 **Create a merge commit**（不要 Squash / Rebase），保留 develop 的提交历史；合并后不要删除 `develop`。
4. 合并后 CD 自动构建、推送不可变标签镜像并部署；按 [`docs/OPERATIONS.md`](OPERATIONS.md) 观察健康检查与部署结果。出现问题时走 CD 的 `.last_good_tag` 回滚流程。
5. 发布后 `develop` 已包含被合入 `main` 的全部提交，无需反向合并；继续从最新 `origin/develop` 拉新分支即可。

如果本地复验意外产生了新提交，说明 develop 内容发生了变化：先走开发 PR 合入 `develop`，重新等待 CI，再重新执行 5.1，不要直接把这些提交 push 到 `develop`，更不能直接带入 `main`。

### 5.3 紧急修复（hotfix）

1. 从 `origin/main` 创建 hotfix worktree，仅修紧急问题：

   ```powershell
   git fetch origin --prune
   .\scripts\worktree.ps1 new hotfix/<slug> -Base origin/main
   ```

2. 在 hotfix worktree 中完成修复，本地 `verify` 通过后 push，PR base 选 `main`；`Release Source Policy` 允许 `hotfix/*`，其余 CI 检查同样必须全绿并完成审批。
3. 合并 `main` 后立即把修复回灌 `develop`：从 `origin/develop` 新建 `chore/backmerge-<slug>` 分支，cherry-pick hotfix 提交（或 `git merge origin/main`），推送后 PR 合入 `develop`。不得让 hotfix 只存在于 `main`。
4. 等回灌 PR 合并、CI 通过后，再从 `origin/develop` 继续日常开发。

## 6. 多 worktree 并行规则

### 6.1 分支与冲突边界

- 一个分支只对应一个 change / 任务卡。同一 change 拆并行任务时，按任务卡 `Allowed Files / Scope` 拆分，并在 handoff 中声明，避免多个 worktree 同时改同一文件。
- 同一文件的同一区域需要并行修改时，不要并行：先合一个，另一个 rebase 后再做。跨模块接口变更先合“契约/接口”分支，其他分支再 rebase。
- 每个 worktree 只在自己的分支上解决冲突；`develop` worktree 不手工解决/提交任何 feature 冲突，develop 只通过 PR 更新。
- 不跨 worktree 复制 `target/`、`.git` 或 index；不把 worktree 当临时分支切换器（不在里面 checkout 别的分支）。
- 不同 worktree 的 OpenSpec handoff / review 文件如果路径相同，会成为合并冲突点：按任务卡拆分文件或在合入顺序上串行。

### 6.2 同步节奏

- 开工前：`git fetch origin --prune` 后从 `origin/develop` 建分支。
- 每次 push / PR 前：`.\scripts\worktree.ps1 sync <branch>`（或 `git fetch origin --prune && git rebase origin/develop`）。
- `develop` 有新合入后：所有仍在开发的任务在 24 小时内（或下次提交前，以先到者为准）rebase。
- 合并后：删除该分支的 worktree 与本地分支（Squash 后用 `git branch -D`，确认 PR 已合并）。

### 6.3 构建与运行资源

| 资源 | 并行规则 |
| --- | --- |
| `target/` | 每个 worktree 独立，可分别 `verify`；不要共享或复用其他 worktree 的 `target/`。 |
| Maven 本地仓库 `~/.m2` | 全机共享（缓存收益）；不要在构建进行中清理它；避免并发执行会写同一 SNAPSHOT 的 `mvn install` / `deploy`。主验证命令是 `verify`。 |
| 单元测试 | Spring 测试使用 `RANDOM_PORT`，可并行跑 `verify`；但 CPU/内存有限，重基准测试不能与其他测试并行，否则会污染延迟数据。 |
| 应用端口 | 启动 gateway 时用环境变量覆盖：`SERVER_PORT`、`MANAGEMENT_PORT`；mock-llm 用 `MOCK_PORT`。例如并行 worktree 分别用 `18080/18081/18090`。 |
| Docker Compose | `compose.yaml` 固定绑定 `127.0.0.1:8080`、`8081`、`3000` 并依赖 Redis。**同一台机器同一时间只运行一套 compose 栈**；即使 `-p` 改项目名也无法避免宿主端口冲突。需要运行时/端到端验证时在指定 worktree 启动，切换工作树前先 `docker compose down`。 |
| `.env` | 每个需要它的 worktree 单独放一份；绝不提交。不要用符号链接在多个 worktree 间共享同一个 `.env`，避免一个任务改坏另一个任务的环境。 |
| `.sdd/` | 本地编排脚本与日志不共享，也不纳入提交。 |
| IDE | 以各自 worktree 目录为 project 分别打开，避免共享 `.idea/` 与构建索引。 |
| 基准测试 | `vthread-bench` 涉及延迟测量时一次只跑一个，排除其他 worktree 的测试/构建负载干扰。 |

### 6.4 清理

- 用 `git worktree list` 核对所有 worktree；已合并分支及时清理。
- `git worktree remove <path>` 会拒绝有未提交改动（含未跟踪文件）的 worktree；脚本 `remove` 默认同样拒绝，只有显式 `-Force` 才会强删。`-Force` 可能永久丢弃该 worktree 中未提交的改动，使用前确认。
- 如果目录被手工删除，运行 `git worktree prune` 清理元数据。
- 删除 worktree 不会删除分支；确认 PR 已合并后再 `git branch -D`。

## 7. 命令速查

| 场景 | PowerShell 脚本 | Git 原生命令 |
| --- | --- | --- |
| 查看全部 worktree | `.\scripts\worktree.ps1 list` | `git worktree list` |
| 新建任务 worktree | `.\scripts\worktree.ps1 new feat/x` | `git fetch origin --prune; git worktree add --no-track -b feat/x ../vthread-llm-gateway-wt/feat-x origin/develop` |
| 同步 feature 到最新 develop | `.\scripts\worktree.ps1 sync feat/x` | 进入该 worktree：`git fetch origin --prune; git rebase origin/develop` |
| 本地验证 | `.\mvnw.cmd -B verify` | Linux/macOS：`./mvnw -B verify` |
| 删除已合并 worktree | `.\scripts\worktree.ps1 remove feat/x` | `git worktree remove ../vthread-llm-gateway-wt/feat-x` |
| 清理失效元数据 | `.\scripts\worktree.ps1 prune` | `git worktree prune` |
| 更新 develop | （不适用，按原生命令） | 在 develop worktree：`git pull --ff-only origin develop` |

Linux / macOS（Git Bash）等价流程：

```bash
git fetch origin --prune
git worktree add --no-track -b feat/m1-common-ir ../vthread-llm-gateway-wt/feat-m1-common-ir origin/develop
git worktree list

# 在 feature worktree 内，确保工作区干净
git fetch origin --prune
git rebase origin/develop
git push --force-with-lease

# PR 已合并后
git worktree remove ../vthread-llm-gateway-wt/feat-m1-common-ir
git branch -D feat/m1-common-ir
git worktree prune
```

## 8. 落地检查清单

- [ ] 远端已有 `develop`；主 worktree 在 `main`，并创建了 `<repo>-wt\develop` 集成 worktree。
- [ ] `main` / `develop` 已配置分支保护与必需检查（含 `main` 的 `Release Source Policy`）。
- [ ] 本规范与 CI 改动通过 `develop` 的开发 PR 验证，再经 `develop → main` 发布 PR 合入。
- [ ] 团队约定：新任务开新 worktree、从 `origin/develop` 拉分支、不在 `main` worktree 写业务代码。
- [ ] 发布 PR 均附带 5.1 的证据；紧急修复均回灌 `develop`。
