<div align="center">
   <img width="217" height="217" src="./screenshots/livecontainer_icon.png" alt="Logo">
</div>

<div align="center">
  <h1><b>LiveContainer</b></h1>
  <p><i>在容器内运行 iOS 应用，无需真正安装。</i></p>
</div>

这是 [LiveContainer](https://github.com/LiveContainer/LiveContainer) 的 fork，基于上游 nightly 构建重新设计界面与交互，核心运行机制与上游一致。软件内部版本号沿用上游。

> [!CAUTION]
> 所有应用都安装在 LiveContainer 容器内运行，容器能访问其中应用的数据，包括钥匙串与登录凭证。请只从本仓库的 Releases 下载，不要使用来路不明的第三方构建。

## 下载

在 [Releases](https://github.com/LinkPass888/LiveContainer/releases) 下载，未签名：

- **独立版** `LiveContainer.ipa`
- **整合版** `LiveContainer+SideStore.ipa`（内置 SideStore）

也可以添加软件源，在 AltStore / SideStore 里直接更新：

- **LP's Source**（独立版）：https://linkpass888.github.io/Sideload/source.json
- **LP's Source +SideStore**（整合版）：https://linkpass888.github.io/Sideload/source-ss.json

## 与上游的区别

- 主页主屏幕式网格，长按图标菜单，可自由摆放
- 自定义背景，深色/浅色分别设置；应用图标跟随系统深浅
- 软件源三分类：按源分组 / 平铺 / 可更新；应用详情页；支持添加 GitHub 仓库作为源；图标缓存
- 下载改为图标进度样式
- 模块可从 IPA 与已安装应用提取
- 内置悬浮返回按钮，设置在软件设置里
- 设置重新分类

## 系统要求

- iOS / iPadOS 15+（多任务需 16.0+）
- AltStore 2.0+ / SideStore 0.6.0+

## 安装与使用

安装、多任务、JIT、模块等通用说明见上游文档：[livecontainer.github.io](https://livecontainer.github.io/docs/intro)（上游文档，部分界面描述与本 fork 不同）。

## 构建

打开 Xcode，把 `xcconfigs/Global.xcconfig` 里的 `DEVELOPMENT_TEAM[config=Debug]` 改为自己的 Team ID 后编译。

## 致谢

- [LiveContainer](https://github.com/LiveContainer/LiveContainer) 上游项目及全部贡献者
- [RyukSign](https://github.com/faroukbmiled/RyukSign)：软件源界面参考
- [LC-Floating-Return](https://github.com/LinkPass888/LC-Floating-Return)：悬浮返回按钮原项目，现已内置

## 许可证

[GNU Affero General Public License v3.0](./LICENSE)，与上游一致。
