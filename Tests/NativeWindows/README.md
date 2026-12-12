# 真实 AppKit 窗口验证

在已有辅助功能访问权的 macOS 图形会话中，从项目根目录运行。首次检查可使用只读模式。脚本不会请求权限。

```sh
VERIFY_ONLY=1 bash Tests/NativeWindows/run.sh 3 0
bash Tests/NativeWindows/run.sh
bash Tests/NativeWindows/run.sh --stress
bash Tests/NativeWindows/run.sh --cycles
bash Tests/NativeWindows/run.sh 1 0 busy
bash Tests/NativeWindows/run.sh 20 0 cycling
bash Tests/NativeWindows/run.sh 20 340 cycling
bash Tests/NativeWindows/run.sh 10 0 burst
bash Tests/NativeWindows/run.sh 10 340
bash Tests/NativeWindows/run.sh 20 595
bash Tests/NativeWindows/run.sh 3 0 managed-all
bash Tests/NativeWindows/run.sh 3 0 managed
bash Tests/NativeWindows/run.sh 3 0 managed-retake
```

默认矩阵共 16 项，包含普通模式 1、3、10 扇窗口的常规与两种快速再点，20 扇的常规及 595 ms 再点，以及 5 项智能收起测试。`--stress` 单独将 10 扇混合手动窗口的 340 ms 再点与 20 扇普通收放交替执行三轮。按单项传参时第一个参数是窗口数，范围为 1 至 20。第二个参数为 0 时等待全部收起并再等 400 ms，为 340 或 595 时指定首次抬起至第二次按下的目标间隔。每次按住约 60 ms。

| 第三个参数 | 预期行为 |
| --- | --- |
| `normal` 或省略 | 全部收起后按原层级展开，焦点请求指向原来最前的窗口。 |
| `managed-all` | 使用应用专属托管规则，所有窗口均由 DockFlip 收起和展开。 |
| `managed` | 预先手动收起最后一扇，DockFlip 往返操作其余窗口。手动收起的窗口全程保持最小化。至少需要两扇。 |
| `managed-retake` | DockFlip 收起全部窗口后，模拟用户自行展开再收起原最前窗。再次点击时，该窗口应继续最小化，焦点请求应指向余下窗口中原先最前的一扇。至少需要两扇，第二个参数必须为 0。 |
| `idle` | 等待展开完成并稳定 500 ms 再第三次点按。核对第三、四、五次操作依次收起、展开、收起。 |
| `cycling` | 第二次松开后 340 ms 再次按下。若首批收起仍在进行且尚未发出还原请求，允许合并第二、三击并保持收起。其余情况须完整展开再收起。 |
| `slow-reply` | 单窗测试适配器暂缓交回已成功的还原回执，第三次点击后立即放行，用于稳定复现还原正在执行的情况。仅适用于 `1 0 slow-reply`。 |
| `busy` | 首次收起后让单窗口测试应用的主线程暂时繁忙，延迟响应还原前的辅助功能查询。每次按压 12 ms，第二击松开后 340 ms 再次点按。核对第三、四、五击的窗口状态。仅适用于 `1 0 busy`。 |
| `burst` | 第三击后，在展开动画进行期间每隔 340 ms 补点两次，核对收起只执行一轮，随后还能正常展开和收起。共七击，至少十扇窗口，第二个参数必须为 0。 |

`--cycles` 共 11 项，包含单窗延迟回执、单窗忙碌及 1、3、10 扇窗口的 `0 idle`、`0 cycling`、`340 cycling`。这些用例读取 WindowServer 实际可见性。`restoreStarted` 表示第三次按下前是否已发出还原请求，`restored` 是当时收到的 AppKit 展开完成通知数。第四、五击各在前一次操作稳定后执行，逐窗核对收放次数、焦点请求和最终 AX 状态。20 扇窗口和 `burst` 可单独运行。

## 结果与边界

- `PASS` 需要实际 AppKit 收放通知序列、最终 AXMinimized、焦点请求目标和事件拦截全部符合预期。子进程激活或窗口成为键盘输入目标也会导致失败。
- `SKIP` 表示无法建立可信的测试前提，例如 macOS 在 AXWindows 中返回应用自身、窗口 ID 缺失或无法确认窗口身份。`DIFF` 表示执行时出现偏差或最终状态无法核验。两种情况均返回非零状态，保留原始输出供诊断。
- 检测到会话锁定时会输出 `STOP` 并以 77 结束。解锁后重新运行。`uncertain` 记录智能模式下资格读取异常，`animationWait` 是观察到同组动画有进展后等待落定的耗时。动画本身不能证明写入成功。
- `second` 是实际两次操作间隔。`minimizedAtPress` 来自子进程通知，不含预先手动收起的窗口。`min` 和 `restore` 分别从相应的鼠标抬起计时至最后一个 AppKit 完成通知。快速再点的还原时间包括等待首批全部收完的时间。
- `AX` 行记录每次写请求距首次按下的毫秒数、返回码与单次调用耗时。低于 1 ms 显示为 0。`readback` 记录超时复核耗时。WindowServer 快照在再点前采样，窗口动画和系统调度会令采样与按下时刻略有差异。
- 每项都从临时目录启动独立 AppKit 子进程和随机标题的屏幕外普通窗口。子进程禁止激活，窗口忽略鼠标且不能成为键盘输入目标。写入只允许作用于已核对随机标题、窗口编号、原始 AX 对象和子进程 PID 的测试窗口，并且仅允许修改最小化状态。子进程在输入管道关闭、父进程退出或超时时回收。测试偏好写入独立的随机域，退出时清除。
- 脚本仅适配临时源码副本，直接调用 DockEventTapService 事件处理函数。模拟 Dock 命中和前台身份，禁用全局事件捕获、合成事件投递、真实聚焦及应用激活。窗口发现、跨进程 AX 最小化和还原、WindowServer 查询、托管观察以及 AppKit 动画实际执行。结果能核对请求聚焦哪扇窗口，真实桌面最终键盘焦点、Dock 命中与跨桌面切换仍需单独验证。
