# FileSight GitHub 发布检查清单

## 本机验收与提交

- [ ] 纯文档改动核对中英文内容、链接、图片和示例
- [ ] 代码改动按[本机构建与验证](BUILD.zh-CN.md)运行相关测试，界面改动从实际入口验收
- [ ] 本机验收通过后核对远端最新提交，直接推送到 `main`
- [ ] 核对远端提交、改动内容和实际页面

## 仓库设置

- [x] 有写入权限的维护者可以直接推送到 `main`，无需 PR 或云端测试
- [x] `main` 保持线性历史，禁止强制推送和删除
- [x] Secret scanning 与 push protection 已开启
- [x] GitHub Topics 已补充 macOS、Swift、本地搜索与隐私标签
- [x] Issue 模板提醒用户移除个人文件名和路径
- [x] `SECURITY.md` 与 Private Vulnerability Reporting 已配置
- [x] 采用 MIT License，明确允许使用、修改与分发源码

## 发布预览版

- [ ] 在本机完整运行搜索、增量索引、沙盒隐私和打包验证
- [ ] 核对 `VERSION`、`BUILD_NUMBER`、安装包版本与 Release 标签
- [ ] 发布 `FileSight.zip` 和 `SHA256SUMS`，将未经 Apple 公证的版本标记为 Pre-release
- [ ] 从中英文 README 下载，核对版本、SHA-256 和 Release 标签指向的提交

## 后续正式分发

- [ ] 申请 Developer ID Application 证书
- [ ] 使用 Hardened Runtime 签名并完成 Apple notarization
- [ ] 从 Pre-release 升级为经公证的正式 Release
- [ ] 配置 tag/commit 签名，提升源码与发布产物的可验证性
