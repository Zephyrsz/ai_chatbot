# Duplex · iOS

用 Xcode 打开 `Chatbot.xcodeproj`，选择 `Chatbot` scheme 和 iPhone 模拟器，然后按 ⌘R。部署目标为 iOS 17。

选择豆包、通义千问或聆芯，点击「开始通话」，结束时点击「挂断」。留空代理地址即可使用随 App 打包的配置直连。首次通话需要允许麦克风权限，真机运行还需要在 Xcode 中选择签名团队。

Xcode 从工程上一级读取 `doubao.cfg`、`qwen.cfg` 和 `lingx.cfg` 并复制到 App 资源中。豆包读取 `doubao_key` 和可选的 `voice_id`，千问读取 `qwen_key`，聆芯读取 `lingx_key` 和可选的 `voice_code`。已有的 `Chatbot/LocalProviders.json` 可为缺少有效密钥的服务提供备用配置。这些资源包含可从 App 提取的凭据，带有这些资源的构建仅供个人安装。

聆芯直连时，App 通过 HTTPS 使用项目 Key 创建会话，再用一次性 ticket 连接 `wss://lingx.cn`。会话就绪后，每 100 ms 上传一帧 16 kHz PCM16，流式播放 24 kHz PCM16 回复。支持一次同会话续签重连。「会话设置」可填写音色库编码，留空使用聆芯账号默认音色。助手配置由聆芯账号管理。

## 让 iPhone 使用 Web 项目的语音服务

1. 在 Mac 的 `chatbot_web` 目录运行 `HOST=0.0.0.0 ./start.sh restart`，让现有服务接受局域网连接。请在可信的局域网使用这个监听方式。
2. 将 iPhone 连到同一局域网。在「会话设置」填写 Mac 的本地主机名和端口，例如 `http://Mac.local:8020`。实际主机名可在 Mac 的「系统设置 → 通用 → 共享」查看。模拟器可使用默认的 `http://127.0.0.1:8020`。
3. 允许 App 使用本地网络和麦克风。确认所选语音服务显示「已配置」，然后开始通话。App 会通过 `/api/config` 读取配置，通过 `/duplex` 发送麦克风音频并接收语音回复。

联网搜索通过代理提供。豆包支持开场白和改口，通义千问的模型由 WSS 地址或代理配置决定。「通话历史」把语音和转写放在「我」与「Chatbot」的消息气泡中，结束通话后可逐条回听。对话与回听音频在本次 App 运行期间保存在内存中。
