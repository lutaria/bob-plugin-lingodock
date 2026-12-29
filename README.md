# 译桥 · LingoDock

在 macOS 的 [Bob](https://bobtranslate.com/) 中用自己的 ChatGPT 订阅翻译选中的文字。一个应用包含 Bob 插件、首次设置和后台助手。日常使用无需 API Key、Codex CLI、Node.js 或终端。

**0.1.0 测试候选版 · 独立开源项目 · 未经 Apple 公证。** 登录与订阅使用取决于 [OpenAI 的开放范围](https://developers.openai.com/siwc/token-sharing-open-source)。订阅、工作区策略、模型可见性和实际可用量可能不同。项目与 Bob、OpenAI 无隶属关系。

## 安装一次

需要已安装 Bob 1.19.0 或更高版本。通用安装包的构建目标为 Apple 芯片 macOS 13 及以上、Intel macOS 14 及以上。实际测试范围见[测试记录](Docs/Testing.md)。

1. 从 [Releases](https://github.com/lutaria/bob-plugin-lingodock/releases) 选择测试版的 `.dmg`。同时核对旁边的 `.sha256`。若尚无预发布，请从源码构建。磁盘映像里已经包含插件。
2. 把 LingoDock 拖入「应用程序」，推出映像，再打开 LingoDock。测试版使用本机临时签名，没有 Developer ID 签名或 Apple 公证。若系统阻止打开，请根据 [Apple 的说明](https://support.apple.com/zh-cn/102445)核实来源和风险，保留系统安全保护。
3. 点 **Continue with ChatGPT**，在系统浏览器确认账号、工作区和订阅用量权限。回到译桥核对模型，点「翻译测试短句」。测试和翻译都会消耗授权额度。
4. 在助手点「安装插件」。Bob 会导入插件。在 **Bob 设置 → 翻译 → 服务 → 添加** 中选择「译桥 · LingoDock」，打开开关并保存。点「验证」检查本机配对和登录准备状态。详见 [Bob 插件用法](https://bobtranslate.com/guide/advance/plugin)。
5. 关闭助手窗口即可在后台运行。需要跨重启使用时，打开「登录 Mac 时启动译桥」。再次打开 LingoDock 可以切换模型、查看用量或退出账号。

<img src="Docs/Setup.png" width="500" alt="译桥的首次设置窗口，分为连接 ChatGPT、连接 Bob、保持后台运行三步">

## 模型、用量与速度

- 首选 **GPT-6.3 Astra**（`gpt-6.3-astra`）和 `low`。助手取当前注册可见的模型列表，按账号和工作区保存选择。首选模型缺失时需手动改选，配置无效时不会切到其他模型。若目录未声明档位，可尝试模型默认、low、medium 或 high，具体支持情况由服务端决定。
- 仅在 OpenAI 返回用量授权后才能推理。可以打开[用量设置](https://chatgpt.com/settings/usage)管理额度。用量达到上限时暂停翻译，确认额度后在助手点「刷新」。译桥本身免费。
- 「翻译测试短句」发送一条固定英译中样例。「测 6 条」连续发送六个独立的公开样例，含中译英和技术段落。首段计时到第一个文本增量，完成计时到完整响应，包含必要的凭据刷新，不含 Bob 画面渲染。测试结果仅在当前窗口内存中展示。
- 每次翻译最多 20,000 个字符，另受本机请求体 256,000 字节上限约束。最多同时处理四个来自 Bob 的翻译。取消请求会丢弃过期结果，已传给 OpenAI 的请求可能仍产生用量。

在一台 Apple 芯片 Mac 上，GPT-6.3 Astra low 三轮共 18 条连续翻译全部完成，平均首段 2.63 秒，平均完成 3.01 秒。计时范围和限制见[真实助手测速](Docs/Testing.md#真实助手测速)。

## 数据去向

Bob 插件只连接 `127.0.0.1:49368` 上已配对的译桥助手。助手把待译文本、源语言、目标语言和翻译指令直接发给 OpenAI。每次请求独立，关闭 Responses 的存储选项，不启用工具。没有项目中转服务器、原文日志或本地译文缓存。OpenAI 的数据处理受其条款和账号设置约束。Bob 的历史记录、已启用的其他翻译服务和系统代理由你的设置控制。

OAuth 凭据保存在 macOS 钥匙串。Bob 沙盒仅保存调用本机译桥的配对信息。**不要转发本机生成的插件文件或沙盒内容。** 详情见[安全说明](SECURITY.md)。

## 常见问题

| 看到的情况 | 怎么处理 |
| --- | --- |
| 本机已配对，验证仍失败 | 回译桥完成浏览器授权，确认有可用模型并翻译测试短句。Bob 的「验证」不调用模型。 |
| 未获准使用订阅或模型 | 检查账号、工作区和用量授权。若模型不可用，手动选择目录中可用的组合。 |
| 无法连接本机助手 | 打开 LingoDock，检查端口冲突和代理是否绕过本机回环地址。 |
| 首次导入后超过 30 分钟、重新安装或配对失效 | 点「安装插件」或「重新配对」，让 Bob 导入后，在原有服务里点「验证」。不必重复添加服务。 |
| 翻译中断 | 检查网络或代理，必要时缩短文本。已显示的部分译文不会作为成功结果交付。 |
| 升级后弹出钥匙串提示 | 临时签名可能随构建改变。请核对软件来源和应用名称。拒绝后，如需继续使用，请在可访问原凭据的版本中先退出并清理，再重新授权。 |

## 升级和卸载

测试阶段统一升级应用和插件，不启用独立插件自动更新。升级前退出助手，用新包替换应用并重新打开。需要更新 Bob 端代码时点「重新配对」，在已有服务中验证。若 Bob 提示覆盖，核对插件标识 `org.lingodock.bob.translate`。

卸载时先在 Bob 移除译桥服务和插件。逐个退出译桥中已连接的账号，点「解除配对」，再选「卸载说明 → 清除本机数据并退出」，最后把应用移到废纸篓。若提示远端撤销未确认，请在 ChatGPT 设置中主动断开连接。

## 从源码构建

开发环境使用 macOS 和包含 Swift、macOS SDK、`lipo` 的 Xcode Command Line Tools。离线测试另需 Node.js 20 或更高版本，无需安装 npm 依赖。

```sh
bash Scripts/test.sh
bash Scripts/package.sh
```

`bash Scripts/package.sh` 在 `dist/` 生成通用 DMG 和 SHA-256 文件，挂载复验签名、架构和内置插件。只构建应用可用 `bash Scripts/build.sh`，产物路径记在 `.build/latest`。`bash Scripts/preview.sh` 使用空账号渲染文档中的设置界面。构建不会从当前 Mac 导出已安装的插件或授权。

Swift 助手只使用系统框架和工具，JavaScript 插件使用 [Bob 内置的 crypto-js](https://bobtranslate.com/plugin/api/builtin)。仓库没有捆绑第三方运行库。源码按 [MIT 许可](LICENSE)提供。
