# 第三方组件

## Mihomo

- 项目：[MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo/tree/Meta)
- 文档：[Mihomo Docs](https://wiki.metacubex.one/)
- 许可：GNU General Public License v3.0，完整文本位于 `Resources/Mihomo-LICENSE.txt`，同时附在应用包内。
- 本地版本输出：`Mihomo Meta v1.19.33 darwin arm64 with go1.22.12 Wed Oct 21 16:48:26 UTC 2026`。
- 本次个人构建的原始二进制来源：本机已有 `/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo`。未读取或复制 Clash Verge 的用户配置、订阅和凭据。
- 原始资源 SHA-256：`94c6fe434317ae5c00c6bc3dd6761fe0734edbd78ae205910108be186b0d968c`。应用内副本会经 ad-hoc 重签，哈希可能不同。
- 未修改引擎功能；Swift 应用通过独立子进程及回环 HTTP API 与其交互。

这是供本机个人使用的构建，未发布或上传。当前没有核验该已安装二进制对应的准确源码提交及完整构建材料。若要对外分发，应先换成可追溯的官方版本或自行构建，准备与所分发引擎准确对应的完整源代码、许可和构建材料；仅附项目网址不代表已满足全部分发义务。

## 原创部分

`Sources` 中的 Swift 代码、图标绘制脚本和界面独立编写。参考对象只用于功能分析，没有打包其专有前端、原生守护进程、品牌、商业后台或私有服务接口。

界面使用 macOS 系统字体和 SF Symbols，无外部字体、图库或运行时 CDN。

## Node.js

- 本机业务运行时：Node.js v22.23.5（darwin arm64）。本地来源 `/Users/a1/.local/node/bin/node`。
- 随应用附带副本，仅链接 macOS 系统库；原始本机运行时没有被修改。
- Node.js 及所包含第三方许可完整文本见 `Resources/Node-LICENSE.txt`，构建时一起放入应用资源。
- 业务服务只监听 127.0.0.1:19443，不使用远程 CDN、外部支付或外部客服服务。SQLite为该运行时内置实验性模块；数据库需要随版本迁移验证。

## 工单图片校验依赖

- pngjs 7.0.0：MIT，来源 https://github.com/pngjs/pngjs 。
- jpeg-js 0.4.4：包级 BSD-3-Clause，解码部分含 Apache-2.0 通告，编码部分含 Adobe 许可；原始通告、LICENSE 和 README 均保留。来源 https://github.com/jpeg-js/jpeg-js 。
- 固定版本源码位于 `Business/src/vendor`，随应用业务资源一起分发。原始源文件未修改，未执行安装脚本；npm 发布包 SHA-512 与逐文件 SHA-256 记录在 `Business/src/vendor/image-codecs.json`。
- 解码仅在本机子进程完成，不上传到图片服务。
