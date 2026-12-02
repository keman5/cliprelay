# ClipNote

账号隔离的云端剪切板，React + Cloudflare Workers + D1。

- 用户名 3–24 字符，或使用邮箱地址（最多 254 字符）；密码 12–20 字符；PBKDF2-SHA256 哈希，不保存明文密码。
- HttpOnly / Secure / SameSite 会话 Cookie；记住登录 30 天，单次会话最多 24 小时。
- 连续输错三次暂停登录 4 小时，暂停结束后每次输错依次暂停 8、16、32 小时；成功登录重置计数，历史记录保留；登录、注册每 IP 每分钟最多 10 次。
- 每账号 1000 条、每条 5000 字符。分类、标签、收藏与内容保存在 D1；并发写入冲突会提示重新加载。
- 无演示账号，无浏览器本地账号认证。旧 demo 本地数据不会上传或自动迁移。
- 支持用户名或邮箱作为账号，邮箱无需验证，暂无密码找回功能，请保存好密码。

## 本地开发

`npm ci`，然后 `bash build.sh`、`npx wrangler d1 migrations apply clipnote --local`，最后 `npx wrangler dev`。通过 Wrangler 提供页面和 API（单独 Vite 仅供静态界面开发）。

## 部署

Cloudflare 账号需拥有 macseek.cc DNS 权限。`npx wrangler login` 后创建 D1：`npx wrangler d1 create clipnote`，将返回 ID 填入 wrangler.jsonc。

执行 `bash deploy.sh`：本地检查、测试、清理 Go 编译缓存、递增版本、构建静态资源，再应用远程迁移并部署 Worker。自动绑定 https://clipnote.macseek.cc。不要在 VPS 构建。

## 验证

`npm test` 运行单元测试。执行 `bash build.sh` 后，运行 `node scripts/verify-web.mjs` 自动创建临时 D1，启动本地 Worker 并运行 API 和 Edge 无头浏览器回归。回归完成后删除测试数据库。默认复用本机 Codex runtime 的 Playwright，也可用 `PLAYWRIGHT_MODULE` 指定已安装的模块。

`node scripts/verify-web.mjs --api-only` 只运行 API 回归，覆盖账号隔离、并发写入、临时锁定和 1000 条 × 5000 中文字符容量。对已有环境单独运行 `node scripts/verify-api.mjs [URL]` 或 `node scripts/verify-browser.mjs [URL]` 时，需通过 D1 清理脚本输出的测试账号。
