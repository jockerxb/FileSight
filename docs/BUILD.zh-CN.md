# 千里眼 · 本机构建与验证

[返回项目首页](../README.md) · [使用指南](USER_GUIDE.zh-CN.md)

仅修改文档时，在本机检查链接、图片和示例即可。修改代码后，按改动范围运行相应测试。发布安装包前，在 Mac 上执行以下全部命令。

需要 Apple Command Line Tools 和 Swift 5.10 或更新版本，无第三方依赖。

```sh
zsh scripts/verify.sh
python3 scripts/verify-privacy.py
zsh scripts/build-app.sh --preview
```

第二条命令验证主程序和扫描进程的沙盒权限。最后一条命令生成 `dist/千里眼.app` 和 `dist/FileSight.zip`，并核对签名与权限。预览构建使用 ad-hoc 签名，未进行 Apple 公证，从网上下载后可能被 macOS 拦截。正式分发需要 Developer ID 签名与 Apple 公证。

自动验证创建临时文件树，检查超过 1000 条结果无截断、同名文件、隐藏文件、package 内部、Unicode 匹配、所有排序方向、重新扫描、范围切换取消及错误上报。测试结束会清理自己的临时文件。

另以四个同时阻塞的辅助进程注入故障，验证超时后能重启 worker，继续扫描队列里未受影响的目录。

SQLite 使用 trigram、短词、拼音和首字母候选索引；搜索先返回当前页，再异步统计总数。FSEvents checkpoint 与文件更新可重复执行，崩溃后会从上一个安全 checkpoint 补齐。自动验证包含持久化重启、离线事件、目录替换绕界、改名、移动、修改和删除测试。

安装更新时先退出千里眼，再运行 `zsh scripts/install-app.sh`。安装脚本会刷新 App 目录时间及系统注册，避免旧开发版记录和保留的旧目录时间使启动器继续显示默认图标；不会重置启动器布局。
