<p align="center">
  <img src="https://raw.githubusercontent.com/tisfeng/ImageBed/main/uPic/icon_512x512@2x.png" height="256">
  <h1 align="center">Easydict</h1>
  <h4 align="center"> Easy to look up words or translate text</h4>
<p align="center"> 
<a href="https://github.com/tisfeng/easydict/blob/main/LICENSE">
<img src="https://img.shields.io/github/license/tisfeng/easydict"
            alt="License"></a>
<a href="https://github.com/polang233/Easydict/releases">
<img src="https://img.shields.io/github/downloads/polang233/Easydict/total.svg"
            alt="Downloads"></a>
<a href="https://img.shields.io/badge/-macOS-black?&logo=apple&logoColor=white">
<img src="https://img.shields.io/badge/-macOS-black?&logo=apple&logoColor=white"
            alt="macOS"></a>  
</p>

<div align="center">
<a href="./README_ZH.md">中文</a> &nbsp;&nbsp;|&nbsp;&nbsp; <a href="./README.md">English</a>
</div>

## 个人版截图增强

[下载 Apple Silicon 版 2.28.3](https://github.com/polang233/Easydict/releases/tag/2.28.3) · [更新说明](changelog/2.28.3.md)

本版采用本地临时签名，和上游共用应用标识。请先退出 Easydict 再替换应用，后续从本仓库的 Releases 页面更新。升级会保留已有服务选择。

**隐私** · 截图翻译默认在本机保存 PNG 原图，可在 **设置 → 截图增强** 中关闭。Apple OCR 在本机运行。macOS 15 及以上可先在系统中下载对应的离线翻译语言包。选用其他服务时，文字或图片会发送到相应服务。

框选屏幕区域即可原位翻译。浮层会区分按钮文字、图标和徽章，尽量匹配原文的字号与颜色。译文较长时，会利用周围的空白换行。

**图文混排** · 使用 Apple OCR 和苹果翻译时，含有路径、文件名或快捷键的句子可以整句翻译。行内标签可能随译文语序移动，代码块和数值单元格通常保留原位。画面中保留的文字在复制时仍可能有识别错误，使用代码或命令前可点“译文”切换回原图核对。

如果浮层显示**重新识别**，说明本次使用了快速识别。发现错字或源语言判断有误时，点它即可用 Apple OCR 再次识别同一张图。

在 **设置 → 截图增强** 中可以分别选择翻译服务和文字提取引擎。

- **截图后显示**默认仅显示原位浮层。点击工具栏的窗口按钮，用已识别的文字打开查询窗口。也可仅显示查询窗口，或两处同时显示。关闭自动显示原位译文后，点“译文”才会翻译浮层。
- **浮层翻译服务**默认使用苹果翻译，在支持的系统上先安装对应的离线语言包。可指定其他服务或在浮层临时切换。要使用本地翻译，在 **设置 → 服务** 中启用 **LM Studio**，连接已启动的本机服务，获取模型列表后选择模型。
- **OCR 服务**与“高级”共用。Apple OCR 支持行框和词框。选择 **LM Studio → OCR 模型**，可以单独指定本机视觉模型。PaddleOCR-VL 支持按行原位翻译，其他本机视觉模型目前只返回文字。剪贴板图片和静默 OCR 使用文字模式。
- **按需提取**可单独指定本机 LM Studio 的视觉模型。启动本机服务，点刷新并选择模型，然后点浮层的“提取”复制正文或 Markdown 表格。普通复制文字仍使用本次 OCR 结果。选择 PaddleOCR-VL 后，还可单独框选公式并复制 LaTeX，或用模型返回的行坐标重新定位译文。选择“恢复原识别结果”可回到初次识别的文字与位置。

<img src="docs/user-docs/images/screenshot-settings.png" width="640" alt="截图增强设置，包括翻译服务、文字提取引擎和 PNG 原图保存选项">

## Easydict

`Easydict` 是一个简洁易用的词典翻译 macOS App，能够轻松优雅地查找单词或翻译文本。

Easydict 开箱即用，能自动识别输入文本语言，支持输入翻译、划词翻译和 OCR 截图翻译，可同时查询多个翻译服务结果。

**支持的服务：** 覆盖 Apple Dictionary、MDict、Apple 翻译、OpenAI、Gemini、Claude、
DeepSeek、Ollama、Claude Code、Codex、DeepL、Google、Bing 等 20+ 词典、翻译、AI、
本地模型和 CLI 服务。完整清单和配置条件见[服务总览](./docs/user-docs/zh/SERVICES.md)。

[**Codex**](./docs/user-docs/zh/GUIDE.md#codex-翻译)支持两种方式：**本机 Codex CLI** 使用已安装并登录的 CLI；
**ChatGPT 登录（内置）** 在 Easydict 中下载 Codex 组件后登录，无需自行安装 CLI。

![Log](https://raw.githubusercontent.com/tisfeng/ImageBed/main/uPic/Log-1688378715.png)

<table>
    <td> <img src="https://raw.githubusercontent.com/tisfeng/ImageBed/main/uPic/iShot_2023-05-28_16.32.18-1685262784.png">
    <td> <img src="https://raw.githubusercontent.com/tisfeng/ImageBed/main/uPic/iShot_2023-05-28_16.32.26-1685262803.png">
</table>

![immerse-1686534718.gif](https://raw.githubusercontent.com/tisfeng/ImageBed/main/uPic/immerse-1686534718.gif)

## 功能特性

- 🚀 开箱即用，自动识别输入语言
- 🖱️ 鼠标自动划词和快捷键划词
- 📸 OCR 截图翻译，静默截图 OCR
- 🔊 多种 TTS 语音服务
- 📚 支持 🍎 [苹果系统词典](./docs/user-docs/zh/How-to-use-macOS-system-dictionary-in-Easydict.md) 和 [系统翻译](./docs/user-docs/zh/How-to-use-macOS-system-translation-in-Easydict.md)
- 🌐 支持 20+ 词典、翻译、AI、本地模型和 CLI 服务
- 🗣️ 支持 52 种可选翻译语言

**如果觉得这个应用还不错，给个 [Star](https://github.com/tisfeng/Easydict) ⭐️ 支持一下吧 (^-^)**

## 贡献

欢迎通过 issue 和 Pull Request 参与 Easydict 的改进。开发流程和 PR 要求请参阅
[贡献指南](./CONTRIBUTING.md)。

### AI 辅助编程

欢迎使用 `Codex`、`Claude` 等编程 Agent 参与 Easydict 的开发。建议选择当前最新、适合
复杂编程任务的 GPT 或 Claude 模型，并仔细 review 和测试最终改动。Agent 开发流程和
review 要求请参阅[贡献指南](./CONTRIBUTING.md)。

## Issue/PR 处理说明

开发者近期比较忙，通常只有周末才有时间集中处理 issue。我们会优先处理 PR（尤其是修复类 PR）。同时邮件和通知积压较多，部分反馈可能无法第一时间看到或回复，敬请理解。

## 安装

### Homebrew 安装（推荐）

```bash
brew install --cask easydict
```

### 手动下载安装

[下载](https://github.com/polang233/Easydict/releases/latest) 最新版本的 Easydict。

> [!NOTE]
> 最新版本支持 macOS 13.0+，如果系统版本为 macOS 11.0+，请使用 [2.7.2](https://github.com/tisfeng/Easydict/releases/tag/2.7.2)

---

## 使用方式

| 使用方式 | 说明 | 预览 |
| --- | --- | --- |
| 输入翻译 | 按输入快捷键（默认 ⌥ + A），输入文本后回车翻译 | ![iShot_2023-01-20_11.28.46-1674185354](https://raw.githubusercontent.com/tisfeng/ImageBed/main/uPic/iShot_2023-01-20_11.28.46-1674185354.gif) |
| 鼠标划词翻译 | 选中文本后出现查询图标，鼠标悬停即可翻译 | ![iShot_2023-01-20_11.01.35-1674183779](https://raw.githubusercontent.com/tisfeng/ImageBed/main/uPic/iShot_2023-01-20_11.01.35-1674183779.gif) |
| 快捷键划词翻译 | 选中文本后按快捷键（默认 ⌥ + D）翻译 | ![iShot_2023-01-20_11.24.37-1674185125](https://raw.githubusercontent.com/tisfeng/ImageBed/main/uPic/iShot_2023-01-20_11.24.37-1674185125.gif) |
| 截图翻译 | 按截图快捷键（默认 ⌥ + S）截取区域翻译 | ![iShot_2023-01-20_11.26.25-1674185209](https://raw.githubusercontent.com/tisfeng/ImageBed/main/uPic/iShot_2023-01-20_11.26.25-1674185209.gif) |
| 静默截图 OCR   | 按下静默截图快捷键（默认 `⌥ + ⇧ + S`），截取需要 OCR 的区域，截图 OCR 结果将自动保存到剪贴板 | ![屏幕录制 2023-05-20 22 39 11](https://github.com/Jerry23011/Easydict/assets/89069957/c16f3c20-1748-411e-be04-11d8fe0e61af)                    |

---

## 文档

- 📖 [完整使用指南](./docs/user-docs/zh/GUIDE.md) - 详细功能说明和配置方法
- 🌐 [服务总览](./docs/user-docs/zh/SERVICES.md) - 完整服务清单和配置条件
- 🔧 [开发者构建指南](./docs/user-docs/zh/GUIDE.md#开发者构建) - 从源码编译运行
- 🍎 [如何使用 macOS 系统词典](./docs/user-docs/zh/How-to-use-macOS-system-dictionary-in-Easydict.md)
- 📚 [如何使用 MDict](./docs/user-docs/zh/How-to-use-MDict-in-Easydict.md)
- 🍎 [如何使用 macOS 系统翻译](./docs/user-docs/zh/How-to-use-macOS-system-translation-in-Easydict.md)
- 🌍 [如何帮助翻译 Easydict](./docs/user-docs/zh/How-to-translate-Easydict.md)

---

## 致谢

- 这个项目的灵感来自 [saladict](https://github.com/crimx/ext-saladict) 和 [Bob](https://github.com/ripperhe/Bob)，且初始版本是以 [Bob (GPL-3.0)](https://github.com/1xiaocainiao/Bob) 为基础开发。Easydict 在原项目上进行了许多改进和优化，很多功能和 UI 都参考了 Bob。
- 截图功能是基于 [isee15](https://github.com/isee15) 的 [Capture-Screen-For-Multi-Screens-On-Mac](https://github.com/isee15/Capture-Screen-For-Multi-Screens-On-Mac)，并在此基础上进行了优化。
- 鼠标划词功能参考了 [PopClip](https://pilotmoon.com/popclip/)。

## 声明

Easydict 为 [GPL-3.0](https://github.com/tisfeng/Easydict/blob/main/LICENSE) 开源协议，仅供学习交流，任何人都可以免费获取该产品和源代码。如果你认为您的合法权益受到侵犯，请立即联系[作者](https://github.com/tisfeng)。你可以自由使用源代码，但必须附上相应的许可证和版权声明。

## 赞助支持

Easydict 作为一个免费开源的非盈利项目，目前主要是作者个人在开发和维护，如果你喜欢这个项目，觉得它对你有帮助，可以考虑赞助支持一下这个项目，用爱发电，让它能够走得更远。

感谢 [@CanglongCl](https://github.com/CanglongCl) 提供的苹果开发者账号，解决了应用 [签名问题](https://github.com/tisfeng/Easydict/issues/2)，让更多人能够方便地使用 Easydict。

<a href="https://afdian.com/a/tisfeng"><img width="20%" src="https://pic1.afdiancdn.com/static/img/welcome/button-sponsorme.jpg" alt=""></a>

<div>
  <img src="https://raw.githubusercontent.com/tisfeng/ImageBed/main/uPic/IMG_4739-1684680971.JPG" width="30%">
</div>

感谢所有支持者的赞助，详情请查看 [赞助列表](./docs/user-docs/zh/SPONSOR_LIST.md)。

---

## Star History

<a href="https://www.star-history.com/?repos=tisfeng%2Feasydict&amp;type=date&amp;legend=top-left">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=tisfeng%2Feasydict&amp;type=Date&amp;theme=dark" />
    <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=tisfeng%2Feasydict&amp;type=Date" />
    <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=tisfeng%2Feasydict&amp;type=Date" />
  </picture>
</a>
