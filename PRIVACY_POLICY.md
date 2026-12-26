# SealedPocket 隐私与数据处理 / Privacy and data handling

## 2.0 开发版

2026 年 12 月 26 日更新，供开发版和上架前核对。使用本机资料库无需注册应用账号。下方另行保留 2025 年的历史文本。

- **本机资料**　媒体原件加密保存。新缩略图加密，旧版缩略图在解锁后分批迁移。文件和目录名称、类型、时间、大小等部分元数据留在本机数据库。旧版内容可能沿用原有存储格式。打开、导出和分享可能生成临时明文。应用会清理自己管理的临时文件，已交给系统或其他应用的副本由接收方管理。
- **授权和屏幕**　选择系统照片、拍摄、扫描、保存回相册、录音和生物识别分别使用系统能力。可选的生物识别解锁用本机钥匙串中的受保护凭据，应用不接收面容或指纹模板。主人可选择在系统报告屏幕被录制或镜像时遮住应用窗口，以及前台把设备翻面锁定。前者不阻止截屏或声音。后者在录音过程中暂停，不保留姿态历史。
- **照片和文字**　授权后在本机处理照片、文档和日记，按所选功能建立加密检索索引，可关闭并清除。相似图比较不建立人物身份库。照片分享前的检查单独运行，临时检测人脸、文字及条码位置。可以选择遮挡、移除原位置数据并生成新的静态图片。检测会有遗漏。直接分享原件或把原件打包仍可能包含拍摄地点等信息。
- **收件箱**　主人可开启系统分享接收。扩展只处理用户送入的内容，将待收资料加密后暂存于主应用和扩展的共享容器。解密所需的私钥保存在主应用私有区域并受主人密钥保护。成功送入收件箱尚未完成入库，需在主人空间中核对、导入或丢弃。
- **备份和分享**　可用独立密码或随机备份码创建加密文件。备份码仅作为对应文件的密码，无法找回登录密码。整库备份包含原件、目录和已保存日记，排除访客空间、最近删除、草稿和购买权益。选中项目打包会另行排除原目录、标签和收藏状态。来自系统「文件」的备份经主人验证后才供打开。持有文件和正确密码的人可读取内容，发送后无法远程收回。
- **自动目录备份**　默认关闭。主人开启后，目录授权与自动备份密码在本机加密保存。前台解锁时，可向所选目录写入加密版本。文件服务商可能联网传输副本并看到文件大小、时间和随机安装代号。另行开启同步新增后，同一目录与密码下的设备可以导入其他设备的新资料，编辑和删除仍只在各自设备生效。关闭自动备份会清除本机保存的授权和备份密码。目录中已有文件需自行管理。
- **电脑读取**　独立 HTML 文件在用户选择的浏览器中本地验证和解密，不需要服务器。请核对读取器来源。提取的文件和 ZIP 为明文，浏览器的下载记录、系统预览、剪贴板及所选目录由用户设备管理。
- **系统服务**　购买和恢复购买使用 Apple StoreKit。购买、访问云端照片或文件、系统备份和用户选择的分享目标可能涉及网络。应用不提供托管的个人云库。

## 2.0 development build

Updated December 26, 2026 for development and pre-release review. The local vault needs no app account. The 2025 policy is retained below for historical reference.

- **Local storage.** Media originals and new thumbnails are encrypted. Older thumbnails migrate in batches after unlock. Some metadata, including names, types, dates and sizes, is kept in the local database. Older records may retain their original storage format. Opening and exporting can create temporary plaintext. The app cleans up files it manages. Copies handed to other apps or the system are under their control.
- **Permissions and screen.** Photo selection, capture, scanning, saving to Photos, recording and biometrics use system services. Optional biometric unlock uses a protected local keychain credential. The app does not receive face or fingerprint templates. Owners can enable a window cover when the system reports recording or mirroring. It does not block screenshots or sound. Optional face-down locking monitors orientation in the foreground, saves no orientation history and skips ongoing audio recordings.
- **Photos and text.** Optional on-device search processes selected kinds of photos, documents and journals, using an encrypted index that can be disabled and cleared. Similarity matching does not build an identity directory. A separate share editor temporarily detects face, text and barcode regions and can create a masked still without the original location metadata. Check the rendered copy for missed areas. Originals, including those in encrypted archives, may contain locations.
- **Inbox.** The owner can enable system sharing into the app. The extension encrypts selected items for a shared local container. The receiving private key is protected by the owner key in the host’s private storage. The owner reviews pending items before importing or discarding them.
- **Backups and sharing.** An archive uses a separate password or a generated backup code. The code cannot reset a login. Full backups contain originals, folders and saved journal entries. Guest spaces, trash, drafts and purchases are excluded. Selections also exclude private folder structure, tags and favorite status. Files opened from the system pass through owner verification. Anyone with the file and password can read it. Sent copies cannot be recalled.
- **Optional folder backups.** The folder grant and backup password are stored encrypted on this device. While the owner vault is unlocked in the foreground, encrypted snapshots can go to the chosen folder. Providers may use the network and see file sizes, times and a random installation identifier. A separate option imports additions between devices using the same folder and password. Edits and deletions stay local. Disabling automatic backup removes the saved folder grant and password on this device. Manage existing archives separately.
- **Desktop reader.** The standalone HTML reader verifies and decrypts files locally in a browser without a server. Verify its provenance. Exported files and ZIPs are plaintext. Downloads, system previews, the clipboard and the selected folders are managed by the computer.
- **System services.** Purchases and restoration use Apple StoreKit. Purchases, cloud photos or files, system backups and chosen share destinations can use the network. The app does not host a cloud vault.

## 历史版本 / Previous version

**最后更新日期 / Last Updated**: 2025年11月18日 / November 18, 2025

---

## 中文版 🇨🇳

### 概述

零网络空间（ZeroNet Space）是一款注重隐私保护的本地加密文件管理应用。我们致力于保护用户隐私，本应用采用零网络请求设计，所有数据均存储在您的设备本地。

### 我们不收集的信息 ❌

零网络空间**不会**收集、存储或传输以下任何信息：

- ❌ 个人身份信息（姓名、邮箱、电话等）
- ❌ 设备信息（设备型号、操作系统版本、设备标识符等）
- ❌ 使用数据（应用使用频率、功能使用情况等）
- ❌ 位置信息
- ❌ 文件内容或文件元数据
- ❌ 加密密钥或密码
- ❌ 任何其他用户数据

### 数据存储方式 ✅

- **本地存储**：所有文件和数据均加密存储在您的iOS设备本地存储空间中
- **加密保护**：使用军事级AES加密算法保护您的文件
- **密钥管理**：加密密钥仅存储在您的设备上，我们无法访问
- **零网络请求**：应用完全离线运行，不进行任何网络通信
- **数据隔离**：应用数据与其他应用完全隔离，受iOS沙盒机制保护

### 数据删除

- 卸载应用后，所有存储在应用沙盒中的数据将被iOS系统自动删除
- 您可以随时在应用内删除单个文件或清空所有数据
- 我们无法恢复已删除的数据，因为没有备份到任何服务器

### 第三方服务

零网络空间**不使用**任何第三方服务，包括但不限于：

- ❌ 第三方分析服务（如Google Analytics、Firebase等）
- ❌ 广告服务
- ❌ 社交媒体SDK
- ❌ 云存储服务
- ❌ 崩溃报告服务

### 应用内购买（In-App Purchase）

- 应用内购买功能由Apple App Store处理
- 我们不存储或访问您的支付信息
- 购买记录由Apple管理
- 有关支付隐私的详细信息，请参阅[Apple的隐私政策](https://www.apple.com/legal/privacy/)

### 权限说明

零网络空间仅请求以下必要的iOS系统权限：

| 权限类型 | 用途说明 | 是否可选 |
|---------|---------|---------|
| 照片库访问 | 导入照片和视频到加密空间 | 必需 |
| 相机访问 | 拍摄照片或视频并加密保存 | 可选 |
| 文件访问 | 导入文档文件到加密空间 | 可选 |
| Face ID/Touch ID | 生物识别解锁应用 | 可选 |

**重要说明**：
- 所有权限仅在您主动使用相关功能时才会请求
- 您可以随时在iOS系统设置中撤销这些权限
- 拒绝权限不会影响应用的核心加密存储功能

### 开源透明

零网络空间是开源应用，代码公开透明：

- **GitHub仓库**：https://github.com/materialofair/zeroNet_Space
- **代码审计**：任何人都可以审查源代码，验证我们的隐私承诺
- **社区监督**：欢迎开发者和安全研究人员审查代码

### 儿童隐私

零网络空间不会故意收集13岁以下儿童的任何信息。由于我们不收集任何用户数据，因此任何年龄的用户都可以安全使用本应用。

### 隐私政策变更

如果我们的隐私政策发生重大变更，我们会：

1. 更新本文档的"最后更新日期"
2. 在GitHub仓库发布更新通知
3. 在应用更新说明中说明变更内容

由于应用无网络功能，我们无法通过应用内通知告知您变更，建议您定期查看本政策。

### 联系我们

如果您对本隐私政策有任何疑问或建议，请通过以下方式联系：

- **GitHub Issues**：https://github.com/materialofair/zeroNet_Space/issues
- **GitHub讨论区**：https://github.com/materialofair/zeroNet_Space/discussions

### 您的权利

根据适用的隐私法律法规（如GDPR、CCPA等），您享有以下权利：

- ✅ **访问权**：由于所有数据存储在您的设备上，您随时可以访问
- ✅ **删除权**：您可以随时删除应用内的任何数据
- ✅ **可携权**：您可以通过导出功能将数据导出
- ✅ **撤回权**：您可以随时在系统设置中撤销权限

**特别说明**：由于我们不收集任何数据，因此不存在需要我们处理的数据请求。

---

## English Version 🇺🇸

### Overview

ZeroNet Space is a privacy-focused local encrypted file management application. We are committed to protecting user privacy. This app uses a zero-network design, with all data stored locally on your device.

### Information We DO NOT Collect ❌

ZeroNet Space **does NOT** collect, store, or transmit any of the following information:

- ❌ Personal identification information (name, email, phone number, etc.)
- ❌ Device information (device model, OS version, device identifiers, etc.)
- ❌ Usage data (app usage frequency, feature usage, etc.)
- ❌ Location information
- ❌ File content or file metadata
- ❌ Encryption keys or passwords
- ❌ Any other user data

### Data Storage ✅

- **Local Storage**: All files and data are encrypted and stored in your iOS device's local storage
- **Encryption Protection**: Uses military-grade AES encryption to protect your files
- **Key Management**: Encryption keys are stored only on your device; we cannot access them
- **Zero Network Requests**: App works completely offline with no network communication
- **Data Isolation**: App data is completely isolated from other apps, protected by iOS sandbox mechanism

### Data Deletion

- Upon uninstalling the app, all data stored in the app sandbox will be automatically deleted by iOS
- You can delete individual files or clear all data within the app at any time
- We cannot recover deleted data as there is no backup to any server

### Third-Party Services

ZeroNet Space **does NOT use** any third-party services, including but not limited to:

- ❌ Third-party analytics services (e.g., Google Analytics, Firebase)
- ❌ Advertising services
- ❌ Social media SDKs
- ❌ Cloud storage services
- ❌ Crash reporting services

### In-App Purchases

- In-app purchase functionality is handled by Apple App Store
- We do not store or access your payment information
- Purchase records are managed by Apple
- For detailed payment privacy information, please refer to [Apple's Privacy Policy](https://www.apple.com/legal/privacy/)

### Permissions Explanation

ZeroNet Space only requests the following necessary iOS system permissions:

| Permission Type | Purpose | Required? |
|----------------|---------|-----------|
| Photo Library | Import photos and videos to encrypted space | Required |
| Camera | Capture photos or videos and save encrypted | Optional |
| File Access | Import document files to encrypted space | Optional |
| Face ID/Touch ID | Biometric app unlock | Optional |

**Important Notes**:
- All permissions are requested only when you actively use related features
- You can revoke these permissions in iOS Settings at any time
- Denying permissions will not affect the app's core encrypted storage functionality

### Open Source Transparency

ZeroNet Space is an open-source application with transparent code:

- **GitHub Repository**: https://github.com/materialofair/zeroNet_Space
- **Code Audit**: Anyone can review the source code to verify our privacy commitments
- **Community Oversight**: Developers and security researchers are welcome to review the code

### Children's Privacy

ZeroNet Space does not knowingly collect any information from children under 13. Since we do not collect any user data, users of all ages can safely use this app.

### Privacy Policy Changes

If there are significant changes to our privacy policy, we will:

1. Update the "Last Updated" date in this document
2. Post update notices on the GitHub repository
3. Explain changes in app update notes

Since the app has no network functionality, we cannot notify you of changes through in-app notifications. We recommend checking this policy periodically.

### Contact Us

If you have any questions or suggestions about this privacy policy, please contact us:

- **GitHub Issues**: https://github.com/materialofair/zeroNet_Space/issues
- **GitHub Discussions**: https://github.com/materialofair/zeroNet_Space/discussions

### Your Rights

Under applicable privacy laws and regulations (such as GDPR, CCPA), you have the following rights:

- ✅ **Right of Access**: Since all data is stored on your device, you can access it at any time
- ✅ **Right to Deletion**: You can delete any data in the app at any time
- ✅ **Right to Portability**: You can export data through the export function
- ✅ **Right to Withdraw**: You can revoke permissions in system settings at any time

**Special Note**: Since we do not collect any data, there are no data requests that require our processing.

---

## 法律声明 / Legal Notice

本隐私政策适用于零网络空间iOS应用的所有版本。使用本应用即表示您同意本隐私政策的条款。

This privacy policy applies to all versions of the ZeroNet Space iOS app. By using this app, you agree to the terms of this privacy policy.

---

**零网络空间团队 / ZeroNet Space Team**  
GitHub: https://github.com/materialofair/zeroNet_Space
