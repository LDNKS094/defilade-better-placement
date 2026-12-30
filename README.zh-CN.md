# Better Placement

[English](README.md) · **简体中文** · [更新记录（英文）](CHANGELOG.md)

为 **Defilade** 增加建筑旋转、半透明模型预览和鼠标周围的可建范围提示。需要 **DefiladeSE**。

## 特性

- 手绘壕沟可穿过道路，挖到路面时自动铺设木板。
- 调整补给车路线，让多个前线基地共用道路，改道前可预览补给收益。
- 拖动改变建筑朝向，让工厂出口朝向你想要的位置。
- 放置前就能看到建筑模型，而不是单纯的色块。
- 绿区标出附近可建范围，不再需要猜测。
- 尽量复用原版和优化逻辑，减少额外性能开销。

[![](screenshots/placement-preview.png)](screenshots/placement-preview.png)

| 不同朝向的坦克掩体 | 沿壕沟布置的建筑 |
| :---: | :---: |
| [![不同朝向的坦克掩体](screenshots/tank-pit-rotation.png)](screenshots/tank-pit-rotation.png) | [![沿壕沟布置建筑](screenshots/base-layout.png)](screenshots/base-layout.png) |

## 安装

1. 安装 DefiladeSE，进程设置保留为 **Auto**。单人游戏支持单进程和 SoloSplit 双进程模式。
2. 将压缩包解压到含有 `Defilade.exe` 的游戏根目录，通常为 `SteamLibrary\steamapps\common\Defilade\`。

## 操作

- 按住鼠标左键拖动选择方向，松开放置。
- 开启**自由旋转**后，拖动时按住 **Ctrl** 可自由定向。

### 补给路线

选中已建成的己方前线基地（FOB），高亮显示补给路线。

- 拖动路线添加路径点，拖动已有路径点调整位置。松开确认，拖动时右键取消。
- 右键点击路径点删除。
- 拖到另一条补给路线上即可并路。蓝色共用段可从任一基地编辑。删除接入点即可解除并路。
- 在两条路线汇合前，把一条拖到另一条上可提前汇合。原接入点保留为路径点，仍有其他路线接入时继续作为接入点。
- 点击 **Reselect Supply Base**，再选择己方基地或地图边缘的补给入口。

## 设置

在模组配置菜单（MCM）中打开 **Better Placement**。

| 选项 | 默认 | 效果 |
| --- | --- | --- |
| 自由旋转 | 关 | 单机拖动时可按住 Ctrl 自由定向。 |
| 真实模型预览 | 开 | 半透明的放置预览。 |
| 放置范围预览 | 开 | 为更多工具显示鼠标周围的可建区域。 |
| 范围边缘渐隐 | 开 | 让跟随鼠标的放置范围在边缘逐渐变透明。关闭后使用原版着色器和描边。 |
| 性能诊断 | 关 | 显示帧耗时，将慢帧记录到 `user://better_placement_perf.jsonl`。即时生效。 |

## 兼容性

沿用原版设施工具和创建流程的模组建筑可自动接入旋转。自定义建造菜单或替换放置逻辑的模组可能冲突。

## 许可证

Better Placement 采用 [MIT 许可证](LICENSE)。游戏资源、DefiladeSE 和第三方模组各自适用原有授权条款。
