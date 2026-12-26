# CodaSimpleTweak

Coda 简洁版插件（dylib）。不改宿主主程序，以插件形式 hook：
底部三按钮（左圆房子 / 中间胶囊 / 右圆笑脸）、自绘竖屏播放页
（沉浸式封面、四行歌词逐字覆盖、上下滑切歌、待播列表）、
摇一摇横竖屏切换、打开自动播放。

源自 YingziPlayer v1.8.23（真机确认的基准版），v0.1.0 起独立成仓，
已剔除无用代码与旧仓库杂文件，行为与基准版一致。

## 已知问题

- 自绘竖屏播放页摇进横屏后，更多菜单仍以竖屏方向显示
  （插件层极限，菜单位置由 UIKit 容器布局决定）。

## 安装

把 `CodaSimpleTweak.dylib` 放进 LiveContainer 的 Coda 专属插件目录。
装前移除旧的 `YingziPlayer.dylib` / `CodaTweak.dylib`，避免双底栏。

## 构建

GitHub Actions（macos-26-intel）自动构建未签名 arm64 dylib，
最低 iOS 16.0，产物在 workflow artifact 里。

## 结构

- `src/CodaSimpleTweak.m` — 插件主体（ObjC，hook 与自绘 UI）
- `src/Bridge.swift` — 读宿主模型状态（Mirror）与原生动作桥

## 封存说明

CodaSimpleTweak v0.1.7 为封存定型版，绑定官方 Coda 0.1.7。
已在官方 Coda 0.1.8 beta 实测不适用；官方更新后本插件不再维护适配。
