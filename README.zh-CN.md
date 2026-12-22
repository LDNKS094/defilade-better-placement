# Better Placement

[English](README.md) · **简体中文**

为 **Defilade** 增加建筑旋转、半透明模型预览和鼠标周围的可建范围提示。需要 **DefiladeSE**。

## 特性

- 拖动改变建筑朝向，让工厂出口朝向你想要的位置。
- 放置前就能看到建筑模型，而不是单纯的色块。
- 绿区标出附近可建范围，不再需要猜测。
- 尽量复用原版逻辑，减少额外性能开销。

[![](screenshots/placement-preview.png)](screenshots/placement-preview.png)

| 不同朝向的坦克掩体 | 沿壕沟布置的建筑 |
| :---: | :---: |
| [![不同朝向的坦克掩体](screenshots/tank-pit-rotation.png)](screenshots/tank-pit-rotation.png) | [![沿壕沟布置建筑](screenshots/base-layout.png)](screenshots/base-layout.png) |

## 限制

- 当前版本旋转工厂后，游戏仍按默认朝向检查位置占用。原出口附近可能无法建造，实际出口也可能被其他建筑堵住。要修正这个问题需要过多干涉游戏本身机制，所以暂时保留这个限制。

## 安装

1. 安装 DefiladeSE。
2. 将压缩包解压到含有 `Defilade.exe` 的游戏根目录，通常为 `SteamLibrary\steamapps\common\Defilade\`。

## 操作

- 按住鼠标左键拖动选择方向，松开放置。
- 开启**自由旋转**后，拖动时按住 **Ctrl** 可自由定向。

## 设置

在模组配置菜单（MCM）中打开 **Better Placement**。

- 新对局使用当前旋转设置。读档沿用存档的旋转模式，未记录模式的存档使用当前设置。
- 模型预览和放置范围在开局或读档时使用当前设置。修改设置无需重启游戏。
- 建议读档时保持模组启用。卸载后建筑可能保留朝向，但出车点和寻路阻挡可能失效。

| 选项 | 默认 | 效果 |
| --- | --- | --- |
| 自由旋转 | 关 | 单机拖动时可按住 Ctrl 自由定向。 |
| 真实模型预览 | 开 | 半透明的放置预览。 |
| 放置范围预览 | 开 | 为更多工具显示鼠标周围 40 米内的可建区域。 |

## 兼容性

沿用原版设施工具和创建流程的模组建筑可自动接入旋转。自定义建造菜单或替换放置逻辑的模组可能冲突。

## 许可证

Better Placement 采用 [MIT 许可证](LICENSE)。游戏资源、DefiladeSE 和第三方模组各自适用原有授权条款。
