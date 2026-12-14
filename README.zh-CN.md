# Better Placement

[English](README.md) · **简体中文**

为 **Defilade Demo** 增加建筑旋转、半透明模型预览和鼠标周围的可建范围提示。需要 **DefiladeSE**。

## 特性

- 拖动改变建筑朝向，让工厂出口朝向你想要的位置。
- 放置前就能看到建筑模型，而不是单纯的色块。
- 绿区标出附近可建范围，不再需要猜测。
- 尽量复用原版逻辑，减少额外性能开销。


[![](screenshots/placement-preview.png)](screenshots/placement-preview.png)

| 不同朝向的坦克掩体 | 沿壕沟布置的建筑 |
| :---: | :---: |
| [![不同朝向的坦克掩体](screenshots/tank-pit-rotation.png)](screenshots/tank-pit-rotation.png) | [![沿壕沟布置建筑](screenshots/base-layout.png)](screenshots/base-layout.png) |

## 安装

1. 安装 DefiladeSE。
2. 将整个 `better_placement` 文件夹复制到 `SteamLibrary\steamapps\common\Defilade Demo\mods\`。
3. 启动游戏，在 SE 模组菜单中选择 **Better Placement**，确认已启用。

安装后的路径应以 `mods\better_placement\mod.json` 结尾。

## 操作

- 按住鼠标左键拖动选择方向，松开放置。
- 开启**自由旋转**后，拖动时按住 **Ctrl** 可自由定向。

## 设置

在模组配置菜单（MCM）中打开 **Better Placement**。**所有设置在下一局生效。**

| 选项 | 默认 | 效果 |
| --- | --- | --- |
| 自由旋转 | 关 | 单机拖动时可按住 Ctrl 自由定向。 |
| 真实模型预览 | 开 | 半透明的放置预览。 |
| 放置范围预览 | 开 | 为更多工具显示鼠标周围 40 米内的可建区域。 |

## 兼容性

沿用原版设施工具和创建流程的模组建筑可自动接入旋转。自定义建造菜单或替换放置逻辑的模组可能冲突。

## 许可证

Better Placement 采用 [MIT 许可证](LICENSE)。游戏资源、DefiladeSE 和第三方模组各自适用原有授权条款。
