# 计算器解锁验证记录（2026-10-08）

## 原因与修复

计算器原先解密 `disguisePassword` 副本后比对输入；副本使用
`identifierForVendor` 派生的字符串加密。开发包与 App Store 包的 vendor ID
可能不同，副本解密失败时密码序列为空，但 `isDisguisePasswordSet` 标记仍存在，
用户留在计算器页且正确密码不触发解锁。旧副本未同步也会匹配过期密码。

计算器现在直接调用 `verifyPassword` 验证主密码哈希，与普通登录共用验证依据，
不再读取设备标识绑定的副本。保持原有数据密码解密及访客验证流程。
旧 Keychain 条目和媒体数据没有清除或重加密。

## 验证命令与结果

```sh
xcodebuild test -scheme ZeroNet-Space -configuration Release -destination 'platform=iOS Simulator,id=7D7DA111-3384-4622-8976-F59F28EFFE4F' -derivedDataPath /tmp/zeronet-auth-release -only-testing:ZeroNet-SpaceTests/CalculatorUnlockTests ENABLE_TESTABILITY=YES
xcodebuild test -scheme ZeroNet-Space -configuration Release -destination 'platform=iOS Simulator,id=7D7DA111-3384-4622-8976-F59F28EFFE4F' -derivedDataPath /tmp/zeronet-auth-release -only-testing:ZeroNet-SpaceTests ENABLE_TESTABILITY=YES
xcodebuild build -scheme ZeroNet-Space -configuration Release -destination 'generic/platform=iOS' -derivedDataPath /tmp/zeronet-auth-device-release CODE_SIGNING_ALLOWED=NO
git diff --check
```

- 修复前：4 项新增测试中 3 项失败；vendor ID 变化和副本缺失时正确密码无法解锁，过期副本可错误触发解锁。访客/错误密码用例通过。
- 修复后：37 项单元测试全部通过，0 项跳过；4 项新增回归测试全部通过。
- iOS arm64 Release 构建通过；未签名，未安装到真机。
- 日志：`/tmp/zeronet-auth-regression-before.log`、`/tmp/zeronet-auth-regression-after.log`、`/tmp/zeronet-auth-device-release.log`。
- 测试使用 UUID 命名的 Keychain service 和独立 NotificationCenter，避免改动正常凭据或触发应用的认证通知。

## 尚需验证

尚未读取用户真机上的故障日志，vendor ID 变化是与症状一致、已由回归测试复现的原因，
并未测量该手机实际的旧/新 ID。未覆盖安装现有 App Store 包到修复发行包的升级过程。
需要发布修复版本后，在原有数据保留的前提下，输入原主密码并按等号验证解锁与媒体读取。
现有 Swift 并发兼容性和资源警告未在本次修复中处理。

# 音频模块验证记录（2026-09-06）

## 验证环境

Xcode / iOS 26.5 SDK，iPhone 17 模拟器。当前机器没有 iPhone 15 模拟器，所以使用可用的 iPhone 17。应用最低版本仍为 iOS 17.6。

模拟器测试使用 `CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=YES` 本地临时签名；未修改项目的开发团队或签名配置。关闭签名的构建可编译，但模拟器登录流程写入 Keychain 会失败。

## 需真机验收

- 麦克风首次授权、拒绝后从系统设置重新授权。
- 录音音质、长时间录制、暂停/继续与来电中断。
- 锁屏/切后台自动结束保存，返回后按现有自动锁定策略重新认证。
- 低存储空间时保留录音供重试；取消、保存完成和退出认证后的临时文件清理。
- 访客模式隐藏音频列表并禁止导入、录音、播放、重命名与删除。
- iOS 17.6 与 iPad 布局尚未在对应运行时验收。

## 构建提示

已有 SwiftData 主线程隔离/Swift 6 兼容性及资源目录未分配图片警告仍存在。本次未更改这些无关配置或资源。

## 已完成的验证

- `xcodebuild -scheme ZeroNet-Space -destination 'platform=iOS Simulator,id=F2782680-DF7F-4426-BD3E-38B904C76527' -derivedDataPath /tmp/zeronet-audio-build build CODE_SIGNING_ALLOWED=NO`：构建通过。
- 最终本地签名测试：`xcodebuild -scheme ZeroNet-Space -destination 'platform=iOS Simulator,id=F2782680-DF7F-4426-BD3E-38B904C76527' -derivedDataPath /tmp/zeronet-audio-build -resultBundlePath /tmp/zeronet-audio-final.xcresult -only-testing:ZeroNet-SpaceTests -only-testing:ZeroNet-SpaceUITests/AudioUITests -parallel-testing-enabled NO -test-timeouts-enabled YES -default-test-execution-time-allowance 90 test CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=YES`。
- 19 项单元测试通过（14 项 XCTest + 5 项 Swift Testing），其中 6 项新增音频测试覆盖格式识别、旧数据兼容、真实 WAV 加密往返、损坏输入拒绝、取消导入及遗留明文清理。
- `AudioUITests.testAudioNavigationAndImportPicker` 通过：底部五项顺序、音频按钮、设置打开/关闭、系统音频文件选择器打开/取消。
- `git diff --check` 通过；`plutil -lint` 检查项目文件和中英文 InfoPlist.strings 通过；构建产物包含 NSMicrophoneUsageDescription。

## 未通过的录音 UI 验证

`AudioUITests.testAudioNavigationRecordingPlaybackAndDelete` 在当前 iOS 26.5 模拟器的 `AVAudioRecorder.prepareToRecord()` 卡住。进程采样落在 AudioToolbox 的 `AudioQueueObject::ConnectToIONodeEffects` / `AQMixEngine_Base::DevLock` 等待；未执行到暂停、保存、重命名、删除等后续断言。切换模拟器输出设备及重启未解决，输出设备已恢复为原系统默认值。不将此用例计为通过，完整录音链路仍需要真机验收。

本次改为只录音的 AVAudioSession.record 类别，播放时单独切换 playback；不启用后台持续录音。已有可解码音频的加密和解密测试通过，但不等同于麦克风硬件验收。


## Public source snapshot verification — 2026-10-25

SealedPocket 1.3.11 (25) Release device-SDK build passed with Xcode 27.1 and signing disabled. Fresh iPhone 17 / iOS 26.5 unit verification passed: 97 XCTest + 21 Swift Testing cases; one restart fixture skipped because this disposable vault had not been set up. Targeted UI verification and limits are recorded in [source snapshot notes](docs/source-1.3.11-build25.md). Full UI/device coverage was not rerun for this publication. Existing Swift 6 isolation/import, deprecated API and asset-catalog warnings remain; application code is preserved from the released source.

## VIP 文件夹验证（2026-11-25）

使用 Xcode 27.2、iOS 26.5 模拟器验证。可使用以下命令在独立测试库中复测，将设备名称替换为本机可用的模拟器。

```sh
xcodebuild test -scheme ZeroNet-Space -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -parallel-testing-enabled NO -only-testing:ZeroNet-SpaceTests \
  -only-testing:ZeroNet-SpaceUITests/VaultFolderUITests -only-testing:ZeroNet-SpaceUITests/AudioUITests
xcodebuild build -scheme ZeroNet-Space -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
```

- 全量单元测试通过 111 项 XCTest 和 21 项 Swift Testing。另有 1 项旧版日记恢复夹具要求专用演示保险库，按其既有条件跳过。
- 14 项新增单元及集成测试通过，覆盖 1.3.11 数据库迁移、重启、跨模块与循环移动校验、同名冲突、删除后提级、权限变化、失败写入回滚，以及 PNG、MP4、PDF 的解密打开和字节比对。
- 6 项新增界面测试全部通过。iPhone 17 Pro 验证系统相册导入和批量移动、录制和移动后播放、笔记归档和重启、VIP 失效后访问、删除非空目录。iPad Air 11 英寸验证五模块分别创建同名文件夹、免费用户限制和访客隔离。
- Release 真机 SDK 构建通过。使用模拟器验证权限与录音流程，未进行物理设备麦克风或正式商店购买验收。
- 旧套件另有 39 项日记、折叠屏及隐私遮罩 UI 用例依赖预置的 SealedPocket-Demo 测试库，在普通模拟器上按条件跳过。多语言已登录导航用例在独立支持 Keychain 的测试环境补跑通过。旧版启动截图库在 166 次成功启动后主动结束，未遍历全部配置。上述文件夹用例均已运行至结束。

### 1.3.13（28）已有项目与 VIP 权益说明

- 在 iPhone 17 Pro / iOS 26.5 上以 1.3.11 的 SwiftData 结构预置照片、视频、旧格式音频、文件及笔记，升级后从界面新建文件夹并移入五类已有项目。重新启动后，每个项目仅出现在对应文件夹中。
- 五个模块覆盖根目录选目标、进入已有文件夹移入项目和新建后立即移入项目。设置页在免费和已解锁状态下均展示 VIP 文件夹权益；十种语言资源均通过编译检查。
- 运行上述单元套件和文件夹界面回归。111 项 XCTest 和 21 项 Swift Testing 通过，专用日记恢复夹具跳过。7 项文件夹界面测试及 1 项独立旧库升级界面测试通过。设置页的两项断言首次匹配到图标，改为匹配说明文本后，两项均重新运行通过。
- 1.3.13（28）的 Release 签名归档通过校验，TestFlight 内部群组已收到此构建。

### 1.3.13（29）移动前预览

iPhone 17 Pro（iOS 26.5）使用两张不同颜色的照片、录音、MP4、加密 PDF 和含照片的加密笔记回归。覆盖长按或批量选中后选择目标、从目标文件夹挑选项目、查看预览后返回并保留勾选、仅移动选中项目，以及重新启动后的归属。检查了模拟器截图中的照片、视频帧、PDF 第一页和笔记附图。关闭预览后，测试库临时目录中未发现此次预览的解密文件。

`xcodebuild test` 全部单元套件通过 111 项 XCTest、21 项 Swift Testing，既有专用日记恢复夹具按条件跳过。5 项针对性的 UI 用例通过。加密 PDF 用例另验证了缓存清空后用错误密码无法取回首页图。Release 签名归档通过，构建号 29。

### 1.4（31）PDF 阅读回归

文件详情和移动项目时的预览均使用 PDFKit 阅读器。针对连续滚动、翻页、输入页码、恢复适合宽度、旋转、返回选择列表、损坏与受密码保护的 PDF，使用真实加密的测试文件验证。自动化使用独立的模拟器保险库。

```sh
xcodebuild test -scheme ZeroNet-Space -destination 'platform=iOS Simulator,name=SealedPocket-PDF14' \
  -parallel-testing-enabled NO -only-testing:ZeroNet-SpaceTests -only-testing:ZeroNet-SpaceUITests/PDFReaderUITests
```

首次回归发现从第 6 页旋转到横屏后显示第 5 页，以及强退后上一次阅读的解密文件可能留存。阅读器在旋转前记录位置并在布局结束后恢复。PDF 临时文件使用独立的受保护目录，关闭阅读器或锁定保险库时删除当前文件，下次启动时清理上次进程的目录。模拟器沙盒观察确认，打开期间存在的 19,056 字节测试 PDF 在上锁后清除。再次打开并强退后，重启到密码页已清除该 PDF，专属目录外的对照文件仍在。

最终构建 31 使用 Xcode 27.2 在 iOS 26.5 的 iPhone 17 Pro 和 11 英寸 iPad Air 模拟器上复测。iPhone 共 143 项，142 项通过、0 项失败，1 项旧日记专用演示库准备测试按条件跳过。7 项 PDF 界面用例全部通过。iPad 的全窗口文件阅读、文件夹预览和快速连点 3 项全部通过。核对了正文页号与工具栏页码，连续点击两次从第 1 页抵达第 3 页，从第 6 页旋转后仍停在第 6 页。关闭文件夹预览后保留勾选，取消后文件仍在原处。

使用 `xcrun xcresulttool get test-results summary` 核对两份结果，合计 145 项通过、0 项失败、1 项跳过。`xcodebuild archive` 成功，`codesign --verify --deep --strict` 通过，归档内版本为 1.4（31）。本次设备交互使用模拟器，未做物理设备验收。

Apple 于 2026-11-25 22:27（北京时间）接受 1.4（31）审核提交，页面显示「等待审核」。送审时已核对「手动发布此版本」。TestFlight 的同一构建已关联现有 2 人内部群组「内测的小伙伴」，并已保存中英文测试说明。苹果审核提交 ID 为 `92eab704-f482-42e0-8899-7d1c95c24098`。

### 2026-12-13 · SealedPocket iOS 本地 P0 回归

只用 Xcode 27.2 和三台 iOS 27.2 专用模拟器的虚构库。原始工作区的额度回归用例先复现了 74 项再写入 2 项会得到 76 项且密文残留。修正后整批拒绝，仍为 74 项并清理两份密文。另测 0、6、74、75 项和删除后释放名额。界面实测 74 项时选 2 项、退出付费、调整选择、存 1 项，再选择 2 项并通过本地 StoreKit 买断，接续后只新增 2 项。

- 最后一次单元批次通过 164 项（143 项 XCTest 与 21 项 Swift Testing），失败 0 项。2 个专用库准备用例在普通设备上按条件跳过，分别在日记和额度模拟器上通过。合并为 166 项，包含测试库准备。
- 分批 UI 最终通过 35 项。合计按用例名去重 201 项，最终失败 0 项、无未处理的条件跳过。统计采用各用例最后一次实际执行结果，包含修正后复跑的文件选择器回调、日记导出及双屏模拟器后台锁定。核对过 10 种语言首设、主要页辅助功能标签、最大辅助字号日记输入、文件夹、PDF、访客、退款、恢复、商品加载失败与待批准。StoreKit 使用本地测试配置。
- 经系统相册和“文件”导入后，免费跨库导出交给系统分享面板的 2 份 PNG、MP4、PDF、M4A 共 5 份文件名和 SHA-256 全部与虚构输入相同。另一次单库导出仅含 2 份 PNG。重复尝试损坏及空 PDF 后库存不变。只保证本次从系统取得的版本，实况照片仅保留静态图。无法补回此前转码丢失的信息。
- 早期整套尝试因重复执行启动配置被停止，未计入上述分批结果。仍有 34 项依赖专用场景、手工操作或签名环境的 UI 用例条件跳过。旧导航定位曾导致 3 项音频用例失败，修正后导入入口已通过。未启用宿主麦克风，因此录音播放删除、文件夹录音移动播放这 2 项未复验，使用合成 WAV 和 M4A 验证了音频保存与取回。未验证真机、真实交易、iCloud 素材或其他接收应用的保存行为。
- 未签名 Release 构建通过。仍有 Swift 6 并发兼容和弃用 API 警告。未改商品、价格、项目构建配置或发布状态，未上传。

以下为分批运行的命令形式。使用隔离的模拟器及虚构样本，UI 用例按专用设备与准备顺序运行。额度库需要空库和色卡，混合导入另需本机“文件”内的 P0Batch 虚构样本。

~~~sh
xcodebuild -scheme ZeroNet-Space -destination "platform=iOS Simulator,id=$DEVICE" -derivedDataPath "$DD" -parallel-testing-enabled NO test -only-testing:ZeroNet-SpaceTests -resultBundlePath "$RUN/unit.xcresult"
xcodebuild -scheme ZeroNet-Space -destination "platform=iOS Simulator,id=$DEVICE" -derivedDataPath "$DD" -parallel-testing-enabled NO test -only-testing:"ZeroNet-SpaceUITests/$CASE" -resultBundlePath "$RUN/$BATCH.xcresult"
xcrun xcresulttool get test-results summary --path "$RUN/$BATCH.xcresult"
xcodebuild -scheme ZeroNet-Space -configuration Release -destination 'generic/platform=iOS' -derivedDataPath "$RELEASE_DD" CODE_SIGNING_ALLOWED=NO build
git diff --check
~~~

## 2026-12-13 · 离线跨库搜索

仅在隔离的 iOS 27.2 模拟器上使用虚构资料。按“测试目标、类名、方法名”去重，通用设备跳过的准备或生命周期用例以各专用设备复验结果为准。合计通过 183 项（含单元及测试库准备 174 项、界面 9 项），失败 0 项，剩余跳过 0 项。通用设备的 4 项条件跳过均已在对应设备通过。未对所有历史 UI 用例做全量遍历。Release 无签名构建和 git diff --check 通过。

- 搜索专项在相片、文件和日记入口验证免费示例与付费页、主人授权、三类结果、直接打开 PDF 第 2 页、回到原图和日记、清除、重新打开和后台锁定。已有 VIP 用本地测试权益模拟。
- 在 98 篇加密日记、1 张合成印刷照片、1 份三页文字 PDF 中执行 20 个预设查询，目标均在前三。还验证了两种密文格式、损坏与无文字材料、暂停后重开、编辑与删除后失效、移动更新路径、访客限制和锁定中断。该样本不能用于估计真实照片的 OCR 准确率。
- 额外回归覆盖 PDF 缩放与翻页、锁定后强退再开、日记免费导出、重启恢复与访客不可见、74 / 75 调整选择、无可恢复购买提示、StoreKitTest 单次买断接续和冷启动权益。额度模拟器首次启动报告系统数据迁移异常，重启后通过系统选择器实测两批导入与交易断言。
- 不涉及线上交易或真机。未验证超大库性能、复杂拍照环境、系统语言资源差异。每份照片或 PDF 限 32 MiB，单份 PDF 最多 500 页，每项正文最多 20 万字符，索引文字预算约 8 MiB。

以下命令使用不同的空白测试设备 UUID 和可写构建目录。搜索设备命名为 SealedPocket-Search-Duo，日记设备名以 SealedPocket-Demo- 开头，额度设备为 SealedPocket-P0-Quota-Duo 并预置两张虚构色卡。日记首次启动设置测试库后再准备恢复资料。购买使用 StoreKitTest 本地配置。

~~~sh
runVaultBatch() {
    local device="$1" buildDir="$2" batch="$3"
    shift 3
    xcodebuild -scheme ZeroNet-Space -destination "platform=iOS Simulator,id=$device" -derivedDataPath "$buildDir" -parallel-testing-enabled NO test "$@" -resultBundlePath "$RUN/$batch.xcresult" &&
        xcrun xcresulttool get test-results summary --path "$RUN/$batch.xcresult"
}
runVaultBatch "$PDF_DEVICE" "$READER_DD" reg1 \
    -only-testing:ZeroNet-SpaceTests \
    -only-testing:ZeroNet-SpaceUITests/PDFReaderUITests/testFilesReaderScrollZoomJumpAndBoundaries \
    -only-testing:ZeroNet-SpaceUITests/PDFReaderUITests/testRapidNextTapsAdvanceTwoPages \
    -only-testing:ZeroNet-SpaceUITests/PDFReaderUITests/testLockAndForceRelaunchCloseReader
runVaultBatch "$SEARCH_DEVICE" "$DD" ui3 \
    -only-testing:ZeroNet-SpaceUITests/VaultSearchUITests \
    -only-testing:ZeroNet-SpaceTests/VaultSearchFixtureTests \
    -only-testing:ZeroNet-SpaceTests/VaultLookupTests
runVaultBatch "$DIARY_DEVICE" "$DD" diary1 -only-testing:ZeroNet-SpaceUITests/DiaryUITests/testFreeDiaryExportOpensShareSheetWithoutMembership
runVaultBatch "$DIARY_DEVICE" "$DD" diary2 -only-testing:ZeroNet-SpaceTests/DiaryRestartFixtureTests -only-testing:ZeroNet-SpaceUITests/DiaryUITests/testRestartRecoveryAndGuestIsolation
runVaultBatch "$QUOTA_DEVICE" "$READER_DD" quota1 -only-testing:ZeroNet-SpaceTests/ImportReviewTests/testPrepareFictionalQuotaVault -only-testing:ZeroNet-SpaceUITests/ImportReviewUITests/testFreeSubsetThenLocalPurchaseResumesOnce
xcodebuild -scheme ZeroNet-Space -configuration Release -destination 'generic/platform=iOS' -derivedDataPath "$RELEASE_DD" CODE_SIGNING_ALLOWED=NO build
git diff --check
~~~

## SealedPocket iOS · Pro 多访客空间（2026-12-13）

### 范围

独立副本模式，仅适用于本机。沿用已有永久 VIP 商品。主人二次验证后管理、分配或保留副本。各身份使用独立的数据容器、媒体目录、加密密钥、日记恢复区和搜索索引。已有空白访客密码继续进入旧空白界面。访客复制、编辑或删除不改动主人原件。已导出的副本无法撤回。关闭外部分享会限制依赖系统快速查看的文档，PDF 仍使用内置阅读器。无法安全读取的日记草稿会阻止相关取回、撤回或销毁操作，避免无提示丢失。

### 回归命令

Xcode 27.2，iOS 27.2，iPhone Duo。每个变量都指向单独创建的临时模拟器编号，资料仅为虚构样本。复测时需要相应设备名，测试使用名字保护已有数据。仅使用测试包内置的 StoreKit 本地配置。运行命令如下，省略输出目录和日志重定向。

~~~sh
function runGuestSpaceRegression() {
    local device="$1"
    shift
    xcodebuild -scheme ZeroNet-Space -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO test "$@"
}
# SealedPocket-Pro-Calculator-Duo
runGuestSpaceRegression "$CALCULATOR" -only-testing:ZeroNet-SpaceTests -only-testing:ZeroNet-SpaceUITests/GuestCalculatorUITests
# SealedPocket-Pro-Sandbox-Duo，管理测试前先在空模拟器准备独立的虚构库
runGuestSpaceRegression "$MANAGEMENT" -only-testing:ZeroNet-SpaceTests/GuestSpaceFixtureTests/testPrepareSyntheticGuestSpaces
runGuestSpaceRegression "$MANAGEMENT" -only-testing:ZeroNet-SpaceUITests/GuestManagementUITests/testOwnerManagesOnlyNewSpace
# 另一台全新的 SealedPocket-Pro-Sandbox-Duo
runGuestSpaceRegression "$SANDBOX" -only-testing:ZeroNet-SpaceTests -only-testing:ZeroNet-SpaceUITests/GuestSpacesUITests -only-testing:ZeroNet-SpaceUITests/GuestManagementUITests/testFreeOwnerCanKeepAndWithdrawWithoutBuying
# SealedPocket-Search-Duo
runGuestSpaceRegression "$SEARCH" -only-testing:ZeroNet-SpaceTests/VaultSearchFixtureTests
# SealedPocket-P0-Quota-Duo
runGuestSpaceRegression "$QUOTA" -only-testing:ZeroNet-SpaceTests/ImportReviewTests/testPrepareFictionalQuotaVault
# SealedPocket-PDF14
runGuestSpaceRegression "$READER" -only-testing:ZeroNet-SpaceTests/PDFReaderTests/testPrepareReaderUIVault
# SealedPocket-Demo-Guests-Duo
runGuestSpaceRegression "$DIARY" -only-testing:ZeroNet-SpaceUITests/DiaryUITests/testFreeDiaryExportOpensShareSheetWithoutMembership
runGuestSpaceRegression "$DIARY" -only-testing:ZeroNet-SpaceTests/DiaryRestartFixtureTests -only-testing:ZeroNet-SpaceUITests/DiaryUITests/testRestartRecoveryAndGuestIsolation
xcodebuild -scheme ZeroNet-Space -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
git diff --check
~~~

### 验证结果与边界

- 按目标、类、方法去重后，184 项单元及集成测试、6 项界面测试通过，0 失败，0 未补跑跳过。两轮全量单元测试各跳过 5 项限定模拟器的用例，已分别在搜索、PDF、导入额度和日记专用模拟器通过。只针对访客相关流程和关键回归运行 UI 测试，未跑完整 UI 测试库。
- 先后修正测试输出路径重用、同名确认按钮定位，以及 PDF 容器覆盖子控件辅助功能标识的问题。复测通过。撤回和永久删除的界面实测包含删除后旧密码被拒绝。授权损坏日记与媒体混合批次时验证回滚。已验证不同访客日记索引隔离、旧会话拒绝预览、访客副本独立和撤回后索引失效。
- 全流程使用合成资料。照片、音频和视频的跨库测试以虚构二进制样本验证内容、归属与权限，实测 UI 分配使用生成的 PDF，日记用实际加密记录。中文免费入口测试确认本机交易记录为空。未改商品、价格、版本、发布状态或提交远端。
- 无签名 Release 构建成功，仍有 Swift 6 并发兼容警告，包括 GuestTransfer.previewMedia 的 SwiftData 查询宏对 MediaItem 键路径的 Sendable 警告。新增文案共 69 条，每条覆盖 10 种语言。未实测所有语言的排版。
- 未验证真机与生产交易、后台与双窗口同时切换、真实相册权限组合、超大媒体占满磁盘、断电恢复和全部外部格式预览。未把模拟器结果当作发布验收。

## 2026-12-26 · SealedPocket 2.0（34）本地开发版

### 测试结果

- Xcode 27.3、iOS / iPadOS 27.2 模拟器。通用的 ZeroNet-SpaceTests 共 223 项，211 项通过、0 项失败、12 项按设备条件跳过。日记重启 1 项、访客 2 项、额度 1 项、PDF 1 项、资料保护 5 项、搜索 2 项另在专用模拟器全部通过。按用例去重，最终 223 项通过、0 项失败、0 项未补跑。只读库写入失败和取消文件传输的日志来自预期的异常路径。
- 界面测试按方法去重选跑 38 项，最终 38 项通过。资料保护 10 项、五库目录 7 项、PDF 7 项、日记 4 项、检索 3 项、访客与计算器 4 项、导入 1 项、多语言及密码设置 2 项。PDF 在 iPhone、iPad 各通过 7 项。测试目录另有 53 个方法本次未运行，包括需手动折叠、特定输入法、麦克风、商店截屏准备等流程。购买仅使用本地模拟环境。
- 两个独立模拟器之间通过系统「文件」保存并读取备份，换用不同的登录密码。五份原件在迁入及删除后找回两次比对中均与发送端逐项匹配。另验了 73 个名额已用的部分恢复、重启后续写日记和 128 MiB 加 509 字节的分块往返。
- 在开发前源码的临时副本构建旧版，写入样本后原位升级。两个旧缩略图已封装，原件、日记的密文摘要及标识和目录不变。另测冻结的 1.5 磁盘模型。本地工程版本字段原为 1.4（34），没有用当前商店包做真机升级。
- 通用 iOS 无签名 Release 与 arm64 模拟器 Release 构建通过。编译产物含十种语言，新增 85 条文案的格式占位符校验通过。仍有原有 PDFKit 的 Sendable、日记排版及视频播放隔离、音频选项弃用等警告。

### 复测和边界

- 原件完好、缩略图损坏时，旧实现会中断备份。现在省略不可用的预览并报告数量，原件损坏依然阻断。针对性测试先失败后通过。
- 短标题日记的列表行中部曾无法点开。扩大有效点击区域后按相同位置复测，恢复、续写、保存和重新登录后阅读均通过。
- iPad 从页面底部滑动仅唤起程序坞时，后台锁定用例不能成立。改用系统主屏幕动作，单项复测和 iPad 全部 7 项 PDF 测试通过。
- [复测顺序、备份范围与上线前检查](docs/SealedPocket-2.0/验收记录.md)。未覆盖真实设备与交易、真实云盘和低存储断电、完整 UI 测试库及独立安全审查。未上传或发布。

## 2026-12-26 · SealedPocket 2.0（34）增强版

- 构建通过。Xcode 27.3，iOS 17.6 起。验证了通用 iOS Release（关闭签名）、arm64 模拟器 Release 和测试构建。没有签名真机包、商店提交或真机实测。分享扩展正式分发需设置主应用与扩展的共用应用组。
- 常规单元与集成 286 通过、0 失败、19 条件跳过。另行准备专用测试库后，去重统计 305 通过、0 失败、0 未执行。各用例和条件跳过的补测批次见[测试明细](docs/SealedPocket-2.0/测试明细.json)。
- 界面测试目录共 120 项，分批选跑后 117 通过、0 失败、0 条件跳过、3 未运行。不同模拟器及准备步骤不可互换。历史尝试包含设备动画等待超时、系统选择器变化、测试定位和时序问题。不能将同一方法在一台设备通过解释为另一台也已通过。
- 自动检查覆盖应用和分享扩展的诊断输出、Swift 备份与离线读取器互通及三个浏览器引擎的本地读取。分别从 1.3.11 和 1.4 测试安装原位升级到 2.0 交付包，真实 1.5 商店版升级尚待真机验证。
- 构建日志中仍有旧版 Swift 并发、平台 API 废弃或可用性等警告，未将警告处理视为发布完成。测试选择、未测硬件、签名、真实云盘与重现步骤见[使用与验收记录](docs/SealedPocket-2.0/验收记录.md)。

交付的 arm64 模拟器 Release 已实测全新安装、从两个旧安装升级、主人复核、选择两项加密分享、访客隔离、iPad PDF 跳页和图文日记重做后重启。每次安装后对照压缩包，核对主应用、分享扩展可执行文件与内嵌读取器。其余方法分批运行，包括系统权限、文件损坏、后台锁定、旧资料模型与跨设备读回。模拟购买只使用 Xcode 本地 StoreKit 环境，没有真实交易。常规套件中的 `testDiskSaveFailureRestoresLiveMembershipAndFolderHierarchy` 刻意制造保存失败并检查回滚。该用例出现的 SwiftData 拒绝写入日志符合预期。

十种语言各自走过首次密码校验、登录、影音导航、设置与可点击的恢复购买入口。对照片、文件、笔记和设置的控件运行了可访问性描述检查。日记测试覆盖撤销、重做、混合样式、插图移动、最大字号、返回手势、草稿恢复和锁定后重开。未逐屏人工审校翻译，也没有覆盖真实用户使用 VoiceOver 的完整流程。

**日记写入**　一次 iPad 复测在重做后、自动保存完成前强制终止，重启时少了最后一个句号。普通输入会合并 0.7 秒内的连续修改。现在工具栏的撤销和重做会立即安排后台保存，等待此前正在进行的加密完成，并检查当前会话与修订版本。单元测试快速撤销再重做加粗，核对仅写入一次、重新解密后格式相同。Duo 紧凑界面及 iPad 均验证了切换栏目后撤销确实改变正文、重做还原全文，等「已保存」后强制结束进程，重开核对标题、逐字正文和两张插图。一次 iPad 测试在隐藏键盘前等待控件稳定超时，单独复测通过。尚在保存时强制结束进程仍可能丢失最近的输入。

iPhone 17 和 iPad Pro 11 英寸（M5）分别通过 7 项 PDF 阅读测试。修正了 iPad 输入页码时浮动数字键盘遮挡操作按钮的情况。iPad 早期批次有超时或主动终止。后续单项及全套复测均通过，全套中 Xcode 等待系统动画的时间较长，耗时不能用作用户操作延时。iPad 另测了 8 项资料保护操作，包括取消保存、主人验证、访客隔离、大字号、重复文件、整库提醒与备份码校验。

Duo 模拟器的「文件」提供器未能完成往返，因此另在 iPhone 17 上实测。部分专用 iPhone 17 的测试名称以 Duo 结尾，只用来选择对应的资料准备方法。还在同一台空白测试机上装入六张合成图卡、PDF 与虚构日记，检查中文和英文的相片、文件、笔记和影音四个栏目。合成截图仅供内部验证，没有上传商店。本轮在 Device Hub 操作模拟器开合，没有使用物理折叠屏设备或麦克风。iPad 模拟器使用系统拼音键盘逐个点按 zhongwen，候选未提交时切换斜体没有改变组词，选择「中文」后仍加粗、未套用斜体，保存后重开读回一致。真机输入、实际支付、云服务和硬件功能的覆盖范围有限。

**折叠过程中操作**　Xcode 27.3 可以编译铰链角度接口，但 iPhone Duo 27.2 模拟器拒绝读写。改由测试人员操作 Apple Device Hub，自动化测试确认前台状态、窗口尺寸和屏幕内容。首次尝试时，应用级截图在内屏曾得到黑帧，旋转时也出现应用报告尺寸和实际窗口不符。改用前台窗口截图并检查画面非空。只有窗口确实切换并且内容检查通过才记录结果。测试等待系统动画有时长达 60 秒。

- 相片搜索、全选、带键盘的日记草稿都经过开合。标题与正文都保留，点「完成」后正文一致。草稿初测引用了旧的「保存」控件，改为通过「完成」的固定标识定位后复测。
- 另用含中英文、列表和两张图片的日记，实测从 466 × 678 点的外屏切到 951 × 669 点的内屏，旋转至 669 × 951 点，再转回横向，最终回到 466 × 678 点的外屏。五个阶段逐一比对正文、输入区域高度与「完成」可点状态，结束编辑后仍有两张插图。截屏按阅读方向展示并缩小。

**图文和启动**　写作演示测试改为从正文的两个插图占位符中间匹配输入的句子，避免依赖旧的无障碍标签。相片证据页也已复测。早期启动批次 `sampleLaunch` 多次运行相同配置，主动中止并排除。此后 `distinctLaunch` 按语言、外观和方向明确列出全部 40 种组合，逐项核对界面文字、方向和明暗模式，并重跑了语言检查。启动性能用例通过，没有用这次模拟器耗时做性能排名。

Xcode 用 `-enumerate-tests` 识别的 425 个方法与明细逐名核对一致，未禁用任何方法。相同用例在不同语言、方向和设备上多次执行按一个方法计。启动截图只用于验证启动和检查首屏，不代表已完成该配置下的操作流程。

两项录音流程需要麦克风，另一个方法要求在系统分享面板手工点「拷贝」。本轮没有操作系统剪贴板来完成该用例。已验证音频选择器、文件导入与导出、系统分享面板和分享收件箱。录音和手工拷贝仍应分别复测。

未选跑的界面方法包括 `AudioUITests` 2 项、 `DuoAdaptiveUITests` 1 项。具体方法可在明细中筛选 `Not run`。

## 2026-12-27 · SealedPocket 2.0（34）文件夹交互

- 本轮覆盖相片、视频、音频、文件和笔记。[改版前后实测、操作步骤与复测命令](docs/SealedPocket-2.0/文件夹交互.md)列出适用范围。免费导入上限仍为 75 项。无新增 SwiftData 字段。
- Xcode 27.3，iOS 17.6 起。通用 iOS Release（关闭签名）、arm64 模拟器 Release 和测试构建均通过。两次 Release 各报告 13 条已有 Swift 编译警告，涉及 DiaryTypography.swift 6 条、PDFReaderView.swift 6 条及 EncryptionService.swift 1 条。本轮未修改这三个文件。
- 按 Xcode 枚举的方法标识去重。常规单元与集成检查 306 通过、0 失败、20 条件跳过。另用专用空库和合成资料补跑后，326 通过、0 失败、0 遗留跳过。界面库 136 项，选跑 60 项，60 通过、0 失败、0 跳过、76 未运行。22 项文件夹界面方法全部覆盖。以上为分批修正后的结果。
- 早期测试发现新建后回到根目录、同名文件夹难区分、iPad 弹窗过小及主线程准备音频等问题。修正后重新验证。测试工具还遇到键盘焦点切换、系统相册提示延迟和 iPad 等待动画结束超时，已分批复测。未将中断批次计为成功。
- 运行环境为 iOS / iPadOS 27.2 模拟器。用旧版开发源码 1.4（34）的测试库原位安装本次模拟器 Release 包，核对目录、记录归属与原件。未核验商店 1.5 安装包升级、真机和 17.6 运行时。录音及录音后移动用例需要麦克风，未执行。音频导入选择器、合成音频播放、多选、切换目录和批量移动已测。购买用本地 StoreKit 测试配置。未操作真实交易、手工拷贝或商店发布。

## 2026-12-27 · 2.0（34）隐私政策入口与清单

- 首设密码、普通密码解锁和设置的「关于」区域新增十语隐私政策链接，目标与商店配置一致。更新 2.0 中英文政策，保留旧版历史文本。公开地址使用主分支，发布时须确认该地址已展示获准的新版政策。
- 补充磁盘空间展示用途 85F4.1，保留写入前检查用途 E174.1。通用 iOS Release 未签名构建和 Apple Development 签名构建通过，检查主应用、扩展的签名、应用标识和共享群组。未执行 App Store 分发、真机安装或交易。完整测试构建报告 14 条既有 Swift 警告，涉及 DiaryTypography、PDFReaderView、EncryptionService 及 DiaryTests。
- iPhone 17 模拟器，iOS 27.2，Xcode 27.3。常规单元和集成套件 327 项，307 通过、0 失败、20 条件跳过。跳过项要求专用空库、规模样本、配对媒体、系统分享或跨设备恢复的前置状态。上轮的专用样本结果单列，未计入本次数量。检查 1,277 条语言资源及 152 个 Swift 源文件的日志调用。
- 本轮针对入口和布局选跑 MultilingualUITests 与 LocalizationLayoutUITests，按方法去重 7 通过、0 失败、0 跳过。iPhone 17 和 iPhone SE（第 3 代）分别验证十语首设错误、登录、设置和恢复购买入口。SE 另跑 5 项语言与布局回归。检查 App 内链接存在、设置及初始页可点状态和稳定网址，未在自动化测试中访问外部网站。
- 早期首设测试曾在键盘展示后点偏确认框、无法点按完成按钮。复用可见区域内滚动与稳定点击，再次实测通过。未将早期失败次数计入通过数，未重跑其余界面方法。真机需另测外部跳转、返回后的锁定与分享收件箱。
