# 千里眼（FileSight）

修改搜索面板、设置、首次引导、预览或相关交互时，先阅读 [filesight-interactions](skills/filesight-interactions/SKILL.md)。

## 本机验收与提交

- 纯文档改动在本机检查链接、图片和示例。代码改动按[本机构建与验证](docs/BUILD.zh-CN.md)运行相关测试，界面改动从实际入口验收。
- 用户要求更新 GitHub 时，本机验收通过后直接推送到 `main`，无需提交 PR 或等待云端测试。
- 推送前核对远端最新提交。若远端有新改动，先同步并复验受影响的部分，禁止强制推送。推送后核对远端提交和实际页面。
