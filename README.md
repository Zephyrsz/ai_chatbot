# Duplex · iOS

用 Xcode 打开 `Chatbot.xcodeproj`，选择 `Chatbot` scheme 和 iPhone 模拟器，然后按 ⌘R。部署目标为 iOS 17。

选择豆包或通义千问，点击「开始通话」，结束时点击「挂断」。默认使用 `Chatbot/LocalProviders.json` 中的 WSS 地址和密钥。首次通话需要允许麦克风权限，真机运行还需要在 Xcode 中选择签名团队。

`Chatbot/LocalProviders.json` 已被 Git 忽略。它作为资源随本机构建的 App 打包，适用于本地使用。分发构建应移除这个文件，并通过代理管理上游密钥。配置按 `doubao` 和 `qwen` 分组，每组包含 `endpoint`、`apiKey`、`model`、`speaker` 和 `instructions`。

要使用代理，在「会话设置」填写代理地址。模拟器可填写 `http://127.0.0.1:8020`。真机可填写可访问的 HTTPS 地址或同一局域网中 Mac 的地址，例如 `http://Mac.local:8020`。清空该字段可恢复直连。联网搜索通过代理提供。豆包支持开场白和改口，通义千问的模型由 WSS 地址或代理配置决定。对话与回听音频在本次 App 运行期间保存在内存中。
