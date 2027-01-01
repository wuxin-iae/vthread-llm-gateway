## 变更说明

- Change / Task：
- 影响范围：

## 分支类型

- [ ] 开发分支 → `develop`（Squash merge）
- [ ] 发布 PR：`develop` → `main`（仅限 develop 验证通过后；Merge commit）
- [ ] 紧急修复：`hotfix/*` → `main`（已登记回灌 `develop` 的任务）

## 验证证据

- [ ] 已在最终提交上本地执行 `.\mvnw.cmd -B verify`，退出码 0（Linux/macOS：`./mvnw -B verify`）
- [ ] CI 全部通过，且没有绕过失败检查
- 本地验证结果摘要（提交 SHA / 时间 / 结果）：
- CI 运行链接：
- 行为验收结论（OpenSpec 任务卡、handoff、review；无则写 N/A）：

### 发布 PR（`develop → main`）必填

- develop SHA：
- develop push CI 运行链接：
- 集成 worktree 本地复验结果：
- release-blocker / 未解决评审：无（或列出）

### 紧急修复（`hotfix/*`）必填

- 回灌 `develop` 的 PR / 任务：
