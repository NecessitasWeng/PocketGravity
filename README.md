# PocketGravity — iOS 15 原生移动 AI Agent (Antigravity 手机版)

**PocketGravity** 是一款纯原生 SwiftUI 打造的 iPhone AI Agent 客户端，严格面向 **iOS 15.0+**（完整覆盖 **iOS 15.4.x / 15.4.3 / 15.8.x**），内置 **TrollStore 巨魔免签打包流水线**、**OpenAI 通用 API Key + OAuth 2.0 认证**、**多步自主联网与工作区沙盒工具**，并原生兼容 **标准 `SKILL.md` 技能生态**。

---

## 核心特性

1. **严格适配 iOS 15.0+（零三方 Swift 依赖）**
   - 仅使用 Apple 原生框架（SwiftUI / UIKit / CryptoKit / AuthenticationServices / Network / JavaScriptCore / WebKit / PhotosUI），不调用任何 iOS 16/17 独占 API。
   - 针对 iOS 15.4 `URLSession` 分片特征，内置 **UTF-8 字节级行缓冲 SSE 客户端**，彻底杜绝中文多字节截断乱码。
   - 内置 **Keychain + AES-GCM 自动兜底保险库**，即使在无特殊签名的 TrollStore / 重签环境下也不会因 `-34018` 丢失 API Key。

2. **全能模型认证：API Key + OAuth 2.0**
   - **OpenAI 通用兼容协议**：支持自定义 Base URL（OpenAI、DeepSeek、OpenRouter、硅基流动、Moonshot、第三方中转站、局域网 Ollama），支持 `GET /models` 一键拉取模型列表与多模态图片识别（Vision）。
   - **OpenRouter 一键 OAuth (PKCE)**：内置 `127.0.0.1` 本地回环回调服务，点击按钮直接拉起官方授权页换取专属 Key。
   - **通用 OAuth 2.0 (PKCE + 自动刷新)**：支持回环回调（`http://127.0.0.1:<port>/callback`）和自定义 Scheme（`pocketgravity://oauth/callback`），自动管理 `refresh_token`。
   - **OAuth 2.0 设备码登录 (RFC 8628)**：适配 GitHub Models 等 Device Authorization Grant 服务。

3. **Antigravity 风格自主智能体与工作区**
   - **16 项内置 Agent 工具**：
     - 联网调研：`web_search`（Bing RSS 默认免 Key 直连友好 + DuckDuckGo 自动兜底 + SearXNG / Tavily / Brave）、`fetch_url`（正文抽取）
     - 本地工作区：`list_files`、`read_file`、`write_file`、`edit_file`、`search_files`、`delete_file`
     - 技能加载：`read_skill`（按需加载 `SKILL.md` 及配套参考文档）
     - 本地算力与任务规划：`run_javascript`（JavaScriptCore 沙盒）、`update_plan`（顶部实时任务进度清单）
     - 记忆与手机联动：`memory_read`、`memory_write`、`get_clipboard`、`set_clipboard`、`run_shortcut`（Apple 快捷指令）、`get_device_context`
   - **工作区可视化预览**：所有文件直接暴露在 iPhone「文件 App → 我的 iPhone → PocketGravity → Workspaces」，支持在 App 内直接 **WKWebView 实时渲染 HTML Artifact** 与 Markdown 报告。
   - **双安全模式**：支持 `Auto`（自动执行）与 `Ask`（写文件/删文件/写剪贴板/调用快捷指令前弹窗审批）。

4. **无缝接入现有 `SKILL.md` 技能**
   - 完整解析 Antigravity / Claude Code 标准的 YAML Frontmatter (`name` + `description`) 及正文与附带 `references/` 目录。
   - **3 种方式接入现有 Skill**：
     1. **文件 App / AirDrop 直拷贝**：把电脑上的整个技能文件夹复制到 `文件 App → 我的 iPhone → PocketGravity → Skills/`，回 App 点击「扫描本地目录」。
     2. **App 内导入**：在「Skills」页右上角 `+` 选择「导入 `SKILL.md` 文件」或「导入整个 Skill 文件夹」。
     3. **GitHub / 网址一键拉取**：粘贴 GitHub `SKILL.md` 页面链接（自动转 raw）或粘贴 Markdown 原文。

---

## 一键云端编译 `.ipa`（Windows 无需 Mac）

本项目已配置 GitHub Actions 工作流 `.github/workflows/build-ipa.yml`，使用 GitHub 免费 `macos-15` 运行器自动编译：

1. 在 GitHub 新建一个仓库（Public 或 Private 均可）。
2. 在本目录执行推送：
   ```bash
   git init
   git add .
   git commit -m "Initial PocketGravity iOS 15 Agent"
   git branch -M main
   git remote add origin https://github.com/<你的用户名>/<你的仓库名>.git
   git push -u origin main
   ```
3. 打开 GitHub 仓库 → **Actions** 标签页，等待约 2–3 分钟编译完成。
4. 在本次构建底部的 **Artifacts** 中下载成品：
   - **`PocketGravity-TrollStore-IPA`**（内含 `PocketGravity-TrollStore.ipa`，已由 `ldid` 注入 Keychain 权限，**巨魔 TrollStore 直接导入安装、永久有效**）
   - **`PocketGravity-Unsigned-IPA`**（标准未签名包，可用于 AltStore / SideStore / Sideloadly / 爱思助手自签）

> 提示：你也可以推送形如 `git tag v1.0.0 && git push origin v1.0.0` 的标签，GitHub Actions 会自动创建一个 Release 并附带两个 `.ipa` 下载直链。

---

## 首次使用配置

1. 用 **TrollStore** 打开 `PocketGravity-TrollStore.ipa` 安装。
2. 打开 App，切换到右下角 **「设置」**：
   - **方式 A（API Key）**：点开「OpenAI / 通用中转」右侧编辑图标 → 填入 Base URL 与你的 API Key → 点击「拉取模型」选择模型 → 点击「测试接口连通性」→ 保存。
   - **方式 B（OAuth 一键登录）**：点开「OpenRouter (一键 OAuth)」→ 点击「使用 OpenRouter OAuth 一键登录」完成授权即可；或新建「自定义 OAuth 2.0 (PKCE) / 设备码」配置。
3. 切换到 **「Skills」** 页导入你现有的 `SKILL.md` 技能文件夹。
4. 回到 **「Agent」** 页即可像手机版 Antigravity 一样开始自主调研、写代码与运行技能！
