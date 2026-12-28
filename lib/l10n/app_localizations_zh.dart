// ignore_for_file: deprecated_member_use

// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Chinese (`zh`).
class AppLocalizationsZh extends AppLocalizations {
  AppLocalizationsZh([String locale = 'zh']) : super(locale);

  @override
  String get files => '文件';

  @override
  String get libraryLabel => '收藏与历史';

  @override
  String get transfers => '传输';

  @override
  String get settings => '设置';

  @override
  String get home => '根目录';

  @override
  String get root => '根目录';

  @override
  String get ok => '确定';

  @override
  String get cancel => '取消';

  @override
  String get save => '保存';

  @override
  String get delete => '删除';

  @override
  String get rename => '重命名';

  @override
  String get open => '打开';

  @override
  String get preview => '预览';

  @override
  String get download => '下载';

  @override
  String get inspect => '详情';

  @override
  String get refresh => '刷新';

  @override
  String get back => '返回';

  @override
  String get folder => '文件夹';

  @override
  String get emptyFolder => '此文件夹为空';

  @override
  String get quickAccess => '快捷访问';

  @override
  String get addSite => '添加站点';

  @override
  String get editSite => '编辑站点';

  @override
  String get deleteSite => '删除站点';

  @override
  String get sitesTooltip => '切换站点';

  @override
  String get displayName => '显示名称';

  @override
  String get baseUrl => '服务器地址';

  @override
  String get username => '用户名（匿名可留空）';

  @override
  String get password => '密码';

  @override
  String get allowInsecureTls => '允许自签名 HTTPS 证书';

  @override
  String get testConnection => '测试连接';

  @override
  String get backToParent => '返回上级目录';

  @override
  String get searchThisFolder => '搜索或过滤当前目录';

  @override
  String get switchToGrid => '切换到缩略图网格';

  @override
  String get switchToList => '切换到详细列表';

  @override
  String get inspectorPane => '属性面板';

  @override
  String get uploadFile => '上传文件';

  @override
  String get newFolder => '新建文件夹';

  @override
  String get newTabTooltip => '新建标签页';

  @override
  String get openExternalApp => '使用外部应用打开';

  @override
  String get copyProxyLink => '复制代理直链';

  @override
  String get pinToQuickAccess => '固定到快捷访问';

  @override
  String get unpinFromSidebar => '取消固定';

  @override
  String get selectAll => '全选';

  @override
  String get toggleGridPreview => '网格图片实时预览';

  @override
  String get confirmDeleteTitle => '确认删除';

  @override
  String get sortName => '按名称（自然排序）';

  @override
  String get sortSize => '按大小';

  @override
  String get sortModified => '按修改时间';

  @override
  String get colName => '名称';

  @override
  String get colSize => '大小';

  @override
  String get colModified => '修改时间';

  @override
  String get appearanceSection => '外观与显示';

  @override
  String get themeModeLabel => '主题模式';

  @override
  String get themeSystem => '跟随系统';

  @override
  String get themeLight => '浅色';

  @override
  String get themeDark => '深色';

  @override
  String get languageLabel => '界面语言';

  @override
  String get fontSizeLabel => '界面字体大小';

  @override
  String get fontSizeSubtitle => '自动适配系统 DPI，可按屏幕观感微调文字缩放';

  @override
  String get browsingSection => '浏览与桌面体验';

  @override
  String get gridPreviewTitle => '缩略图网格实时预览图片';

  @override
  String get gridPreviewSubtitle => '开启后网格视图直接加载并缓存图片缩略图；公网慢速网络可关闭以省流量';

  @override
  String get closeToTrayTitle => '关闭窗口时最小化到任务栏托盘';

  @override
  String get closeToTraySubtitle => '点击右上角关闭按钮时隐藏至托盘图标，后台继续传输';

  @override
  String get privacySection => '隐私与历史';

  @override
  String get historyToggleTitle => '记录浏览与播放历史';

  @override
  String get historyToggleSubtitle => '关闭后将不再记录最近打开的文件与视频';

  @override
  String get clearHistoryTitle => '清空历史记录';

  @override
  String get historyCleared => '已清空历史记录';

  @override
  String get playbackSection => '播放与字幕';

  @override
  String get subtitleEncodingTitle => '字幕编码自动识别';

  @override
  String get subtitleEncodingSubtitle =>
      '自动识别 UTF-8 / GB18030 / Big5 / Shift-JIS，防止中文字幕乱码';

  @override
  String get subtitleFontTitle => '字幕兜底字体';

  @override
  String get subtitleFontSubtitle => '防止 TV 或系统缺字出现方块，也可将自定义字体放入应用 fonts 目录';

  @override
  String get hwdecModeTitle => '硬件解码策略';

  @override
  String get hwdecModeSubtitle => '自动安全兼顾功耗与稳定；老显卡或花屏时可切换兼容拷贝或软解';

  @override
  String get hwdecAutoSafe => '自动安全';

  @override
  String get hwdecAutoCopy => '兼容拷贝';

  @override
  String get hwdecDisabled => '纯软解';

  @override
  String get videoQualityTitle => '画质与去色带预设';

  @override
  String get videoQualitySubtitle => '全端兼容 libmpv 渲染；高画质启用锐利缩放与去色带，改善动漫与低码率片源';

  @override
  String get qualityFast => '省电流畅';

  @override
  String get qualityBalanced => '均衡';

  @override
  String get qualityHigh => '高画质';

  @override
  String get hdrToneMappingTitle => 'HDR 色调映射';

  @override
  String get hdrToneMappingSubtitle => '改善普通 SDR 屏幕播放 4K HDR 电影发灰的问题';

  @override
  String get bufferSizeTitle => '流媒体预读缓冲';

  @override
  String get bufferSizeSubtitle => '配合本地滑窗代理使用；TV 端建议 32 MB，公网弱网可调至 256 MB';

  @override
  String get audioDownmixTitle => '多声道下混为立体声';

  @override
  String get audioDownmixSubtitle => '解决 5.1/7.1 片源在笔记本或耳机上人声偏小的问题';

  @override
  String get audioNightModeTitle => '夜间模式（人声均衡）';

  @override
  String get audioNightModeSubtitle => '压低爆炸声、抬高对白音量，深夜观影更舒适';

  @override
  String get audioPassthroughTitle => '音频源码直通';

  @override
  String get audioPassthroughSubtitle =>
      '将 AC3 / EAC3 / DTS / TrueHD 直通输出给功放或回音壁';

  @override
  String get subtitleScaleTitle => '字幕缩放大小';

  @override
  String get subtitlePosTitle => '字幕垂直位置';

  @override
  String get subtitleAssOverrideTitle => '强制统一 ASS 字幕样式';

  @override
  String get subtitleAssOverrideSubtitle => '忽略内嵌特效字体，强制应用上方字体与缩放大小';

  @override
  String get customMpvTitle => '高级自定义 mpv 参数';

  @override
  String get customMpvSubtitle =>
      '每行一条 key=value（自动拦截 vo=gpu-next 等会破坏嵌入画面的危险键）';

  @override
  String get customMpvBlockedNotice => '已自动拦截不兼容渲染键：';

  @override
  String get shortcutsSection => '快捷键与鼠标操作';

  @override
  String get mouseShortcutsSummary =>
      '鼠标侧键：目录前进/后退 · 中键点击：新标签页打开目录/关闭标签页 · 拖拽中按 Esc/右键：取消拖拽 · 播放器双击：暂停/播放 · 目录/站点右键：快捷菜单';

  @override
  String get resetShortcuts => '恢复默认按键';

  @override
  String get pressNewKeyHint => '请按下新的按键…';

  @override
  String get credentialStorageTitle => '凭据安全存储';

  @override
  String get localProxyTitle => '本地回环流媒体代理';

  @override
  String get localProxySubtitle => '滑窗环形预读缓存 · 403 自动续期 · 302 重定向鉴权头保留';

  @override
  String get aboutSubtitle => '高性能跨平台 OpenList / WebDAV 客户端 · GPL-3.0';

  @override
  String get transfersTitle => '传输队列';

  @override
  String get favoritesTitle => '我的收藏';

  @override
  String get recentHistoryTitle => '最近打开';

  @override
  String get historyPausedLabel => '历史记录已在设置中关闭';

  @override
  String get noRecentFiles => '暂无最近记录';

  @override
  String get noFavoritesYet => '暂无收藏项目';

  @override
  String get subtitles => '字幕';

  @override
  String get audioTrack => '音轨';

  @override
  String get episodes => '选集';

  @override
  String get playlist => '播放列表';

  @override
  String get autoNext => '自动连播';

  @override
  String get fullscreen => '全屏';

  @override
  String get exitFullscreen => '退出全屏';

  @override
  String get playbackSpeed => '倍速播放';

  @override
  String get subtitlesOff => '关闭字幕';

  @override
  String get embeddedTracks => '内封字幕轨';

  @override
  String get sidecarSubtitles => '同目录外挂字幕';

  @override
  String get fitContain => '适应';

  @override
  String get fitCover => '铺满';

  @override
  String get fitStretch => '拉伸';

  @override
  String get fileInfoNoInlineTitle => '此文件格式暂不支持内联预览';

  @override
  String get linkCopied => '已复制代理直链';

  @override
  String get binaryFallbackBanner => '检测到二进制内容，已阻止乱码渲染';

  @override
  String confirmDeleteBody(Object name) {
    return '确定删除“$name”？此操作不可撤销。';
  }

  @override
  String get copiedJsonBundleToClipboard => '已复制到剪贴板';

  @override
  String get exportOrbisConfiguration => '导出 Orbis 配置文件';

  @override
  String savedTo(String path) {
    return '已导出至 $path';
  }

  @override
  String saveFailed(Object error) {
    return '保存失败：$error';
  }

  @override
  String get selectOrbisSyncConfigJson => '选择 Orbis 同步配置文件 (.json)';

  @override
  String get loadedFileClickImportBelow => '已载入文件，请点击下方「解析并导入」';

  @override
  String failedToReadFile(Object error) {
    return '读取文件失败：$error';
  }

  @override
  String added(int count) {
    return '新增 $count 个';
  }

  @override
  String updated(int count) {
    return '更新 $count 个';
  }

  @override
  String skipped(int count) {
    return '跳过 $count 个无效项';
  }

  @override
  String get msgText => '，';

  @override
  String importedPreferencesApplied(String summary) {
    return '导入成功：$summary，已同步外观与播放偏好';
  }

  @override
  String imported(String summary) {
    return '导入成功：$summary';
  }

  @override
  String importFailedInvalidBundle(Object error) {
    return '导入失败：配置格式无效（$error）';
  }

  @override
  String get crossDeviceConfigSync => '跨设备配置同步';

  @override
  String get l10nExport => '导出配置';

  @override
  String get l10nImport => '导入配置';

  @override
  String get close => '关闭';

  @override
  String get includeSitePasswordsOffBy => '包含站点密码（默认关闭）';

  @override
  String get enableOnlyBetweenYourOwn => '仅在自己完全信任的设备之间导出时开启，切勿截图分享给他人';

  @override
  String get exportBundleCurrentlyContainsPlaintext =>
      '当前导出内容包含明文站点凭据，请用后及时清空剪贴板。';

  @override
  String get includeAppearancePlaybackSettings => '同时导出外观与播放偏好';

  @override
  String payloadSizeBytesQrScan(int bytes) {
    return '配置体积：$bytes 字节 · 可扫码快速导入';
  }

  @override
  String payloadSizeBytesOverLimit(int bytes) {
    return '配置体积：$bytes 字节 · 超出 1,800 字节，请复制或保存 JSON';
  }

  @override
  String get copyJson => '复制 JSON';

  @override
  String get saveJsonFile => '导出到文件';

  @override
  String get pasteOrbisSyncV1Json => '粘贴 orbis_sync_v1 JSON 配置';

  @override
  String get applyAppearancePlaybackSettings => '同时应用外观与播放偏好';

  @override
  String get pasteClipboard => '从剪贴板粘贴';

  @override
  String get loadJsonFile => '载入 .json 文件';

  @override
  String get parseImport => '解析并导入';

  @override
  String couldNotLaunchBrowserOpen(String url) {
    return '无法自动打开浏览器，请手动访问 $url';
  }

  @override
  String get noSavedAdminPasswordYet => '尚未记录管理员密码，可在下方高级选项中点击「重置管理员密码」。';

  @override
  String get copiedAdminPasswordUsernameAdmin => '已复制管理员密码（用户名：admin）';

  @override
  String get localOpenlistLan => '本机 OpenList (局域网)';

  @override
  String get selectOpenlistBinaryOrRelease =>
      '选择 OpenList 可执行文件或官方压缩包 (.tar.gz / .zip)';

  @override
  String get importedOpenlistBinaryClickStart =>
      '已导入 OpenList 内核，点击「启动本机引擎」即可使用。';

  @override
  String get localOpenlist5244 => '本机 OpenList (5244)';

  @override
  String get running => '运行中';

  @override
  String get starting => '启动中…';

  @override
  String get downloading => '下载内核中…';

  @override
  String get extracting => '解压校验中…';

  @override
  String get stopped => '已停止';

  @override
  String get error => '异常';

  @override
  String get notInstalled => '未安装';

  @override
  String get localCloudAggregationServiceOpenlist => '本机网盘聚合服务（OpenList）';

  @override
  String get optionalServiceMount40Cloud =>
      '可选组件：在本机运行 OpenList 聚合 40+ 网盘，已有云端站点无需开启';

  @override
  String get verifyingMd5AndExtractingOpenlist => '正在校验 MD5 并解压安装 OpenList…';

  @override
  String get connectingToGithubReleases => '正在连接 GitHub Releases…';

  @override
  String get detectedAnExistingOpenlistOn =>
      '检测到本机 5244 端口已有运行中的 OpenList，可直接连接它，或继续启动独立托管实例（15244 端口，互不冲突）。';

  @override
  String get connect5244 => '连接 5244';

  @override
  String get localOpenlistStartedConnectedOpen =>
      '本机 OpenList 已启动并自动连接！请点击「打开 WebUI 管理存储」挂载网盘。';

  @override
  String get downloadStart => '一键下载并启动';

  @override
  String get importBinary => '导入本地二进制';

  @override
  String get startEngine => '启动本机引擎';

  @override
  String get replaceBinary => '替换本地二进制';

  @override
  String get openWebuiAdmin => '打开 WebUI 管理存储';

  @override
  String get copyAdminPassword => '复制管理员密码';

  @override
  String get browseNow => '立即浏览';

  @override
  String get restart => '重启';

  @override
  String get stop => '停止';

  @override
  String get quickGuideSignInTo =>
      '使用指引：打开 WebUI 后用账号 admin 登录（密码可点上方按钮一键复制）→ 在「存储」中添加阿里云盘、夸克、115、OneDrive、S3、SMB 等 → 回到 Orbis 刷新目录即可直接浏览与播放。';

  @override
  String get localListeningPort => '本地监听端口';

  @override
  String get enterAValidPortBetween => '请输入 1024 ~ 65000 之间的端口号';

  @override
  String get apply => '应用';

  @override
  String get autoStartWithOrbis => '随 Orbis 启动自动运行';

  @override
  String get startsSilentlyOnDesktopLaunch =>
      '打开桌面端时在后台静默启动，退出 Orbis 时自动清理进程（开托盘保活则持续在线）';

  @override
  String get allowLanAccessShareTo => '允许局域网访问（共享给手机 / 电视）';

  @override
  String get binds0000 => '开启后监听 0.0.0.0（系统防火墙可能弹窗询问），同一 Wi-Fi 下手机/电视可扫码直连';

  @override
  String get lanQuickConnectQr => '局域网扫码连入本机聚合库';

  @override
  String get scanViaConfigSyncImport =>
      '手机 / 电视在「跨设备配置同步 → 导入」中扫描此码，或手动输入上方地址即可共享你在电脑上挂载的所有网盘。';

  @override
  String get includeAdminPasswordInQr => '二维码包含管理员密码（建议在 WebUI 为家人建只读号）';

  @override
  String copiedLanUrl(String url) {
    return '已复制局域网地址：$url';
  }

  @override
  String get copyLanUrl => '复制局域网地址';

  @override
  String get advancedMirrorUpdateLogsUninstall => '高级选项（下载镜像 / 更新内核 / 日志 / 卸载）';

  @override
  String get customGithubMirrorPrefixOptional => '自定义 GitHub 下载镜像前缀（可选）';

  @override
  String get downloadUpdateCore => '检查并更新 OpenList 内核';

  @override
  String get importLocalBinary => '从本地导入文件';

  @override
  String get adminPasswordResetSyncedTo => '已重置管理员密码并同步到钥匙串（新密码已复制到剪贴板）';

  @override
  String get resetAdminPassword => '重置管理员密码';

  @override
  String recentLogs(int count) {
    return '最近运行日志 ($count)';
  }

  @override
  String get copiedLogs => '已复制运行日志';

  @override
  String get copyLogs => '复制日志';

  @override
  String get alsoDeleteOpenlistDataDirectory =>
      '同时删除 OpenList 数据目录（将清除已挂载的网盘配置）';

  @override
  String get uninstall => '卸载内核';

  @override
  String get noOpenlistServerYetLaunch => '没有现成 OpenList 服务？一键启动本机网盘聚合服务 →';

  @override
  String get authenticationFailedCheckUsernameAnd =>
      '认证失败：用户名或密码不正确（请检查大小写与特殊字符）';

  @override
  String get endpointReturned404VerifySubpath =>
      '地址返回 404：请确认反向代理子路径（如 /openlist 或 /dav）是否完整';

  @override
  String get tlsHandshakeFailedEnableAllow =>
      'HTTPS 证书校验未通过：若是局域网自签名证书，请开启下方“允许自签名 HTTPS 证书”';

  @override
  String get couldNotReachServerCheck => '无法连接到服务器：请检查地址、端口及网络连通性';

  @override
  String get pleaseEnterAServerUrl => '请先填写服务器地址（URL）';

  @override
  String get serverUrlIsRequired => '请填写服务器地址（URL）';

  @override
  String get autoFilledFromHostIf => '留空将自动使用服务器域名';

  @override
  String get recommendedNativeServerSearchPagination =>
      '推荐：原生支持服务端搜索、目录分页、缩略图与高速直链';

  @override
  String get universalCompatibleWithOpenlistDav =>
      '通用协议：兼容 OpenList /dav、群晖/威联通 NAS、Nextcloud 等';

  @override
  String get detectedDavPathSwitchTo => '检测到 /dav 路径，点击切换为 WebDAV 协议';

  @override
  String get optionalForPublicSites => '公开只读站点可留空';

  @override
  String get showPassword => '显示密码';

  @override
  String get hidePassword => '隐藏密码';

  @override
  String get advancedRootPath => '高级选项（挂载根路径）';

  @override
  String get startingRootPath => '默认起始路径';

  @override
  String get removeFromFavorites => '取消收藏';

  @override
  String get favoriteFolder => '收藏此目录';

  @override
  String get editPath => '编辑路径';

  @override
  String get actions => '更多操作';

  @override
  String get passwordRequired => '需要目录访问密码';

  @override
  String get directoryPassword => '目录访问密码';

  @override
  String get unlock => '解锁进入';

  @override
  String get local => '本机存储';

  @override
  String get localStorage => '本机存储';

  @override
  String get removeFavorite => '取消收藏';

  @override
  String get reEnableHistoryRecordingTo => '重新开启历史记录后，浏览与播放过的文件将出现在这里';

  @override
  String get filesYouPreviewOrPlay => '最近打开播放或预览的文件将自动出现在这里';

  @override
  String get openEnclosingFolder => '打开所在文件夹';

  @override
  String get newFolderName => '新建文件夹名称';

  @override
  String get moveToDestination => '移动到目标位置';

  @override
  String get copyToDestination => '复制到目标位置';

  @override
  String get target => '将写入';

  @override
  String get moveHere => '移动到此处';

  @override
  String get copyHere => '复制到此处';

  @override
  String get cloudSites => '云端站点';

  @override
  String get localDrives => '本机存储';

  @override
  String get here => '当前';

  @override
  String get readOnly => '只读';

  @override
  String get localShortLabel => '本机';

  @override
  String get current => '当前站';

  @override
  String get crossSite => '跨站';

  @override
  String get readOnlyDestination => '目标位置为只读，无法新建';

  @override
  String get noSameSiteCopyPermission => '当前账号无站内复制权限，请切换到「本机」或其他可写站点';

  @override
  String get destinationIsReadOnlyChoose => '当前目标位置为只读，无法写入；请切换到其他可写位置';

  @override
  String get noSubfoldersHereYouCan => '当前目录无子文件夹，可直接选定此位置';

  @override
  String get confirmPermanentDelete => '确认永久删除';

  @override
  String get folderAndAllOfIts => '文件夹及其全部内容';

  @override
  String get file => '文件';

  @override
  String permanentlyDeleteLocalThisCannot(String itemType, String name) {
    return '确定要永久删除$itemType「$name」吗？此操作将直接从本机磁盘删除，无法撤销。';
  }

  @override
  String permanentlyDeleteThisCannotBe(String itemType, String name) {
    return '确定要永久删除$itemType「$name」吗？此操作将从云端永久移除，无法撤销。';
  }

  @override
  String includingFolderS(int count) {
    return '（含 $count 个文件夹及其内部文件）';
  }

  @override
  String permanentlyDeleteSelectedItemsThis(int count, String folderNote) {
    return '确定要永久删除已选中的 $count 个项目$folderNote吗？此操作无法撤销。';
  }

  @override
  String get noSitesYetAddSite => '暂无站点，点此添加…';

  @override
  String get thisDevice => '本机设备';

  @override
  String get browseLocalDrivesFolders => '浏览本机磁盘与目录';

  @override
  String get couldNotOpenSystemShare => '无法拉起系统分享面板';

  @override
  String get shareFile => '分享文件';

  @override
  String get webdavLinksRequireServerCredentials =>
      'WebDAV 链接访问需要账号密码认证，请勿直接外发给未授权他人。';

  @override
  String get openlistSignedDirectLinkWorks =>
      'OpenList 带签名免登录直链，可在其他设备浏览器或下载器直接打开（请妥善控制传播范围）。';

  @override
  String get copiedShareableDirectLink => '已复制分享直链';

  @override
  String get copyDirectLink => '复制分享直链';

  @override
  String get shareLink => '系统分享链接';

  @override
  String get downloadAndShareFile => '下载并分享文件';

  @override
  String get folderName => '文件夹名称';

  @override
  String get newName => '新名称';

  @override
  String queuedTransferS(int count, String destination) {
    return '已将 $count 个任务加入传输队列 -> $destination';
  }

  @override
  String copiedItemSTo(int count, String destination, String target) {
    return '已复制 $count 项到 $destination · $target';
  }

  @override
  String movedItemSTo(int count, String destination, String target) {
    return '已移动 $count 项到 $destination · $target';
  }

  @override
  String get selectFilesToUpload => '选择要上传的文件';

  @override
  String get localFilePath => '本地文件路径';

  @override
  String queuedFileSForUpload(int count) {
    return '已将 $count 个文件加入上传队列';
  }

  @override
  String get unlockWithPassword => '输入密码';

  @override
  String cloudSitesLocalLocations(int cloudCount, int localCount) {
    return '$cloudCount 个云端站点 · $localCount 个本机位置';
  }

  @override
  String favorites(int count) {
    return '共 $count 项收藏';
  }

  @override
  String recentItems(int count) {
    return '共 $count 条访问记录';
  }

  @override
  String get pressBackAgainToExit => '再按一次返回退出 Orbis';

  @override
  String get createOrUpload => '新建或上传';

  @override
  String get l10nLibrary => '收藏';

  @override
  String selected(int count) {
    return '已选 $count 项';
  }

  @override
  String get pauseHistory => '暂停历史记录';

  @override
  String get resumeHistory => '恢复历史记录';

  @override
  String get addCloudOfflineDownload => '添加云端离线下载';

  @override
  String get clearFinishedTasks => '清空已完成记录';

  @override
  String get sort => '排序方式';

  @override
  String get removeFolderFromFavorites => '取消收藏当前目录';

  @override
  String get addFolderToFavorites => '收藏当前目录';

  @override
  String get loadMore => '加载更多';

  @override
  String get allFilesAccessRequired => '需要本机全盘文件管理权限';

  @override
  String get grantFullLocalStorageAccess =>
      '授权后即可直接浏览本机全部存储目录，并与 OpenList / WebDAV 站点自由双向复制、移动和上传。';

  @override
  String get grantAllFilesAccess => '授予全盘文件管理权限';

  @override
  String get noServer => '未连接站点';

  @override
  String search(String query) {
    return '搜索：$query';
  }

  @override
  String get media => '仅媒体';

  @override
  String get mediaTabLabel => '媒体';

  @override
  String get all => '全部';

  @override
  String get mediaOnlyFilterOnClick => '当前仅显示媒体文件，点击显示全部';

  @override
  String get showingAllFilesClickFor => '当前显示全部文件，点击仅显示媒体';

  @override
  String get clear => '退出搜索';

  @override
  String get searchAction => '搜索';

  @override
  String get searchLibraryAction => '搜索媒体库';

  @override
  String get scanToPair => '扫码配对';

  @override
  String get dPadToMoveOk => '方向键移动焦点  ·  确认键打开  ·  长按确认 / 菜单键收藏与刷新  ·  返回键上级';

  @override
  String get closeSplitView => '关闭双栏分屏';

  @override
  String get toggleSplitView => '开启双栏分屏（跨盘搬运）';

  @override
  String get dragToResizeNameSize => '拖动调整「名称 / 大小」列宽（双击恢复默认）';

  @override
  String get dragToResizeSizeModified => '拖动调整「大小 / 修改时间」列宽（双击恢复默认）';

  @override
  String get copy => '复制';

  @override
  String get copyTo => '复制到…';

  @override
  String get cut => '剪切';

  @override
  String get copyRight => '复制到右栏';

  @override
  String get moveTo => '移动到…';

  @override
  String get renameF2 => '重命名 (F2)';

  @override
  String get clearSelectionEsc => '取消选择 (Esc)';

  @override
  String get speedUnlimited => '限速：不限速';

  @override
  String capS(String speed) {
    return '限速：$speed/s';
  }

  @override
  String loadedOf(int loaded, int total) {
    return '已加载 $loaded / 共 $total 项';
  }

  @override
  String items(int count) {
    return '共 $count 项';
  }

  @override
  String selectedItemsWithDetail(int count, String detail) {
    return '已选 $count 项$detail';
  }

  @override
  String get swrCache => '本地缓存';

  @override
  String active(int count) {
    return '$count 个传输中';
  }

  @override
  String get transferSpeedCap => '全局传输限速';

  @override
  String get unlimited => '不限速';

  @override
  String get customSpeed => '自定义限速…';

  @override
  String pasteHereMove(int count) {
    return '粘贴到此（移动 $count 项）';
  }

  @override
  String pasteHereCopy(int count) {
    return '粘贴到此（复制 $count 项）';
  }

  @override
  String get downloadTo => '下载到…';

  @override
  String get shareLinkQr => '分享直链 / 二维码';

  @override
  String get addToFavorites => '加入收藏夹';

  @override
  String get allLocations => '全部位置';

  @override
  String get browseAllConnectedCloudSites => '一站式浏览所有已连接的云端站点与本机存储磁盘';

  @override
  String cloudSitesCount(int count) {
    return '云端站点 ($count)';
  }

  @override
  String get noCloudSitesYetConnect =>
      '尚未添加云端站点，可连接已有 OpenList / WebDAV，或按需启用本机网盘聚合服务挂载 40+ 网盘。';

  @override
  String get localCloudAggregationService => '管理本机网盘聚合服务';

  @override
  String localDrivesCountHeader(int count) {
    return '本机磁盘与位置 ($count)';
  }

  @override
  String get ro => '只读';

  @override
  String favoritesCountHeader(int count) {
    return '收藏夹 ($count)';
  }

  @override
  String history(int count) {
    return '最近访问 ($count)';
  }

  @override
  String get pauseHistoryShort => '暂停记录';

  @override
  String get resumeHistoryShort => '恢复记录';

  @override
  String get clearHistory => '清空历史';

  @override
  String get rightClickAnyFolderOr => '在文件列表中右键任意文件夹或文件即可添加到收藏夹';

  @override
  String get inspector => '详情';

  @override
  String get closeInspector => '关闭详情面板';

  @override
  String get selectAnItemToInspect => '选择文件或文件夹以查看详细信息。';

  @override
  String get l10nType => '类型';

  @override
  String get path => '路径';

  @override
  String get openFolder => '打开文件夹';

  @override
  String get shareDirectLink => '分享直链';

  @override
  String itemsSelected(int count) {
    return '已选 $count 项';
  }

  @override
  String get fileCountColumn => '文件数';

  @override
  String get folders => '文件夹';

  @override
  String get totalSize => '总大小';

  @override
  String batchDownloadCount(int count) {
    return '批量下载 ($count)';
  }

  @override
  String batchDeleteCount(int count) {
    return '批量删除 ($count)';
  }

  @override
  String get chooseDownloadFolder => '选择批量下载保存目录';

  @override
  String queuedFileSForDownload(int count) {
    return '已将 $count 个文件加入下载队列';
  }

  @override
  String get saveFileAs => '选择保存位置';

  @override
  String get saveFileTo => '保存到本地路径';

  @override
  String get destinationPath => '完整保存路径';

  @override
  String queuedDownload(String name, String destination) {
    return '已加入下载队列：$name -> $destination';
  }

  @override
  String cutItemSPressCtrl(int count) {
    return '已剪切 $count 项（进入目标文件夹后按 Ctrl+V 或右键粘贴）';
  }

  @override
  String copiedItemSPressCtrl(int count) {
    return '已复制 $count 项（进入目标文件夹后按 Ctrl+V 或右键粘贴）';
  }

  @override
  String queuedItemSForTransfer(int count) {
    return '已将 $count 项加入传输队列';
  }

  @override
  String movedItemSHere(int count) {
    return '已移动 $count 项到当前目录';
  }

  @override
  String copiedItemSHere(int count) {
    return '已复制 $count 项到当前目录';
  }

  @override
  String queuedFileSForTransfer(int count) {
    return '已将 $count 个文件加入传输队列';
  }

  @override
  String movedItemSToRight(int count) {
    return '已移动 $count 项到右栏';
  }

  @override
  String copiedItemSToRight(int count) {
    return '已复制 $count 项到右栏';
  }

  @override
  String get customTransferSpeedLimit => '自定义传输限速';

  @override
  String get limitInMbS0 => '速率上限（MB/s，0 表示不限速）';

  @override
  String copiedLocalProxyStreamUrl(String name) {
    return '已复制本机代理流地址（仅供本机播放器）：$name';
  }

  @override
  String get noMediaServersConnectedYet => '还没有连接任何媒体站点';

  @override
  String get connectAnOpenlistOrWebdav =>
      '添加 OpenList 或 WebDAV 站点即可开始高速浏览、串流播放与多线程传输。';

  @override
  String get addFirstSite => '添加第一个站点';

  @override
  String get openSetupWizard => '打开首次启动向导';

  @override
  String get currentFolderOrSiteIs => '当前目录或站点为只读，无法粘贴';

  @override
  String get cannotPasteClipboardItemsHere => '无法将所选内容粘贴到此处';

  @override
  String get backAltLeft => '后退 (Alt+←)';

  @override
  String get forwardAltRight => '前进 (Alt+→)';

  @override
  String get backToAllLocations => '返回全部位置';

  @override
  String get allLocationsShort => '全部位置';

  @override
  String get addCurrentFolderToFavorites => '将当前目录加入收藏夹';

  @override
  String get favoritesNavLabel => '收藏夹';

  @override
  String get recentHistory => '最近访问';

  @override
  String get filterPageEnterToSearch => '过滤本页，回车全库搜索…';

  @override
  String get filterCurrentFolder => '过滤当前目录…';

  @override
  String get searchEntireServerEnter => '回车执行全库搜索';

  @override
  String get clearSearch => '清除搜索';

  @override
  String get hideDotfiles => '隐藏点号隐藏文件';

  @override
  String get showHiddenDotfiles => '显示点号隐藏文件';

  @override
  String get cloudOfflineDownload => '云端离线下载';

  @override
  String get readOnlyAccount => '只读账号无法上传';

  @override
  String get readOnlyCannotCreateFolder => '只读账号无法新建文件夹';

  @override
  String get noCloudSitesYet => '暂无云端站点';

  @override
  String get localLocationsLabel => '本机位置';

  @override
  String get addOrRestoreLocalFolders => '添加或管理侧栏本机目录';

  @override
  String get removeFromSidebar => '从侧栏移除';

  @override
  String get unpin => '取消固定';

  @override
  String get localEngineRunning => '本机引擎 · 运行中';

  @override
  String get localEngineStarting => '本机引擎 · 启动中…';

  @override
  String get localEngineStopped => '本机引擎 · 已停止';

  @override
  String get stopLocalEngine => '停止本机服务';

  @override
  String get startLocalEngine => '启动本机服务';

  @override
  String get openWebuiAdminConsole => '打开 WebUI 管理后台';

  @override
  String get localEngineConsole => '本机引擎控制台…';

  @override
  String get removeFromSidebarTitle => '从侧栏移除';

  @override
  String get pinLocalFolder => '添加本机目录…';

  @override
  String restore(String label) {
    return '恢复「$label」';
  }

  @override
  String get restoreAllDefaults => '恢复全部默认目录';

  @override
  String get chooseFolderToPin => '选择要固定到侧栏的目录';

  @override
  String get closeSplitPane => '关闭分栏';

  @override
  String get select => '勾选用于跨栏传输';

  @override
  String get copyLeft => '复制到左栏';

  @override
  String get moveLeft => '移动到左栏';

  @override
  String get tapOnAnyFolderOr => '点击任意文件或文件夹右侧 ⋮ 即可添加到收藏夹';

  @override
  String get reEnableHistoryRecordingFrom => '可在右上角重新开启访问历史记录';

  @override
  String get tapToGrantFullStorage => '点击授予全盘文件管理权限';

  @override
  String get welcomeToOrbis => '欢迎使用 Orbis';

  @override
  String get addYourFirstSite => '添加第一个站点';

  @override
  String get share => '分享';

  @override
  String get l10nExternal => '外部打开';

  @override
  String cutItemS(int count) {
    return '已剪切 $count 项';
  }

  @override
  String copiedItemS(int count) {
    return '已复制 $count 项';
  }

  @override
  String get paste => '粘贴';

  @override
  String activeTransfersDetail(int count, String detail) {
    return '正在传输 $count 项 · $detail';
  }

  @override
  String get searchMediaLibrary => '搜索媒体库';

  @override
  String get typeMovieOrAnimeTitle => '输入片名 / 番剧关键字，按确认键搜索';

  @override
  String get clearSearchButton => '清除搜索';

  @override
  String couldNotStartPairingServer(Object error) {
    return '无法启动扫码配对服务：$error';
  }

  @override
  String get switchMediaServer => '切换媒体站点';

  @override
  String get scanToPairWithPhone => '手机扫码添加站点';

  @override
  String get msg1ConnectPhoneToThe =>
      '1. 手机与电视连接同一 Wi-Fi\n2. 扫码或浏览器打开下方地址\n3. 输入一次性配对码推送站点配置';

  @override
  String get oneTimePin => '一次性配对码';

  @override
  String get pressBackAgainToExitTv => '再按一次返回退出 Orbis';

  @override
  String get useScanToPairAbove => '使用右上角「扫码配对」添加 OpenList / WebDAV 站点';

  @override
  String get loadingFullDirectoryIndex => '正在加载完整目录索引，请稍候…';

  @override
  String noMediaFilesHereNon(int count) {
    return '当前目录暂无媒体文件（已隐藏 $count 个非媒体文件）';
  }

  @override
  String noItemsInThisFolder(String bucket) {
    return '此目录中暂无 \"$bucket\" 开头项';
  }

  @override
  String get thisFolderIsEmpty => '此目录暂无内容';

  @override
  String get scanQrToAddSite => '扫码配对添加站点';

  @override
  String get showAllFiles => '切换为显示全部文件';

  @override
  String get goUp => '返回上级目录';

  @override
  String get folderBadge => '目录';

  @override
  String get openCardHint => '按确认键打开';

  @override
  String get playView => '按确认键播放 / 查看';

  @override
  String get enterFolderToBrowse => '进入文件夹浏览媒体';

  @override
  String get continueWatching => '继续观看';

  @override
  String get stored => '原样存储';

  @override
  String get deflated => '标准压缩';

  @override
  String method(int methodId) {
    return '压缩方式 $methodId';
  }

  @override
  String get noServerSelected => '尚未选择站点';

  @override
  String extractFailed(Object error) {
    return '解压失败：$error';
  }

  @override
  String extractedImagePreviewUnavailable(String size) {
    return '已解压 $size（无法预览此图片）';
  }

  @override
  String showingFirst256KbOf(String size) {
    return '仅展示前 256 KB（共 $size）';
  }

  @override
  String get archiveListView => '返回文件列表';

  @override
  String get retry => '重试';

  @override
  String page(int pageNumber, String name, String size) {
    return '第 $pageNumber 页：$name（$size）';
  }

  @override
  String localArchiveFiles(int count, String size) {
    return '本地压缩包 · $count 个文件 · $size';
  }

  @override
  String onlinePeekFiles(int count, String size) {
    return '在线直读 · $count 个文件 · $size';
  }

  @override
  String get comicMode => '漫画模式';

  @override
  String directoryIndexedUsingOnlyBandwidth(String size, String percent) {
    return '仅读取 $size 目录索引即可预览（免整包下载，节省 $percent% 流量）。';
  }

  @override
  String get peek => '预览';

  @override
  String get extract => '解压查看';

  @override
  String get chapters => '章';

  @override
  String get light => '纯白';

  @override
  String get sepia => '羊皮纸';

  @override
  String get dark => '夜间';

  @override
  String get decreaseFontSize => '缩小字号';

  @override
  String get increaseFontSize => '增大字号';

  @override
  String get tableOfContents => '章节目录';

  @override
  String get streamingEpubIndexViaHttp => '正在通过 HTTP Range 流式解析 EPUB 目录…';

  @override
  String get thisChapterContainsNoReadable => '本章节暂无文本内容';

  @override
  String get previous => '上一章';

  @override
  String chPx(int current, int total, int fontSize) {
    return '第 $current / $total 章 · ${fontSize}px';
  }

  @override
  String get next => '下一章';

  @override
  String get previousImage => '上一张';

  @override
  String get nextImage => '下一张';

  @override
  String get zoomOut => '缩小 (Ctrl+-)';

  @override
  String get fitPage => '适应页面 (Ctrl+0)';

  @override
  String get zoomIn => '放大 (Ctrl++)';

  @override
  String get previousPage => '上一页';

  @override
  String get nextPage => '下一页';

  @override
  String get truncatedTo256Kb => '仅预览前 256 KB';

  @override
  String get switchedToMedia3HwEngine => '已切换至 Media3 硬解引擎';

  @override
  String get switchedToLibmpvSubtitleEngine => '已切换至 libmpv 字幕引擎';

  @override
  String get muted => '已静音';

  @override
  String get volume => '音量';

  @override
  String get noSubtitleTracks => '无可用字幕轨道';

  @override
  String get brightness => '亮度';

  @override
  String get paused => '已暂停';

  @override
  String get playing => '继续播放';

  @override
  String get switchingEngineResuming => '正在切换播放引擎并恢复进度…';

  @override
  String seekStepS(int seconds) {
    return '快进步进：$seconds秒';
  }

  @override
  String get playbackError => '播放失败';

  @override
  String get retryPlayback => '重试播放';

  @override
  String get more => '更多';

  @override
  String get previousEpisode => '上一集';

  @override
  String seekBackS(int seconds) {
    return '快退 $seconds 秒';
  }

  @override
  String seekForwardS(int seconds) {
    return '快进 $seconds 秒';
  }

  @override
  String get nextEpisode => '下一集';

  @override
  String get hotSwitchEngineMedia3Libmpv => '热切播放引擎（Media3 / libmpv，保留当前进度）';

  @override
  String get aspectRatioHwDecodeSeek => '画幅比例 / 硬件解码 / 快进秒数';

  @override
  String get unmuteM => '取消静音 (M)';

  @override
  String get muteM => '静音 (M)';

  @override
  String get bluRayPgs => '蓝光图形字幕 (PGS)';

  @override
  String get dvdVobsub => 'DVD 图形字幕 (VobSub)';

  @override
  String get assSsa => 'ASS/SSA 特效字幕';

  @override
  String get defaultAudioStream => '默认音轨';

  @override
  String get aspectRatio => '画面比例';

  @override
  String get hardwareDecoding => '硬件解码';

  @override
  String get hotSwitchEngine => '热切播放引擎（保留进度）';

  @override
  String get playbackOptions => '播放选项';

  @override
  String get seekForwardBackStep => '快进 / 快退步进秒数';

  @override
  String sidecarRunningSummary(String url, String extra) {
    return '运行中 · $url$extra';
  }

  @override
  String get installedStopped => '已安装 · 已停止';

  @override
  String get notInstalledOnDemand40 => '未安装 · 按需启用支持 40+ 网盘与存储协议';

  @override
  String get localCloudServiceSubtitle => '本机网盘聚合服务';

  @override
  String get manageLocalService => '管理本机聚合服务';

  @override
  String get mount40CloudDrivesLocally =>
      '适合没有独立 NAS、想在本机直接挂载阿里云盘/夸克等网盘的用户（如已有远程 OpenList 无需开启）';

  @override
  String get manage => '管理服务';

  @override
  String get allowLanAccessMobileTv => '允许局域网访问（共享给手机 / 电视）';

  @override
  String get playerTouchGestures => '播放器触控手势';

  @override
  String get brightnessVolumeSwipesDoubleTap => '亮度/音量滑动、双击快进退与长按倍速';

  @override
  String get leftVerticalSwipe => '左侧上下滑动';

  @override
  String get rightVerticalSwipe => '右侧上下滑动';

  @override
  String get doubleTapSidesToSeek => '左右两侧双击快退 / 快进';

  @override
  String get longPressSpeedBoost => '长按画面倍速';

  @override
  String get playbackVideoEngineTuning => '播放与画质高级调优';

  @override
  String get stepUsedBySeekButtons => '播放器快进/快退按钮、方向键与两侧双击共用的跳转时长';

  @override
  String get msg5Seconds => '5 秒';

  @override
  String get msg10SecondsDefault => '10 秒（默认）';

  @override
  String get msg15Seconds => '15 秒';

  @override
  String get msg30Seconds => '30 秒';

  @override
  String get msg60Seconds => '60 秒';

  @override
  String get customSeconds => '自定义秒数…';

  @override
  String get externalPlayerDirectStream => '外部播放器（直链透传）';

  @override
  String get autoDetectIinaPotplayerMpv =>
      '自动探测（IINA / PotPlayer / mpv / VLC / 系统默认）';

  @override
  String get auto => '恢复自动';

  @override
  String get selectExternalMediaPlayer => '选择外部播放器可执行文件';

  @override
  String get choose => '选择…';

  @override
  String get subtitlesAntiGarble => '字幕渲染与防乱码';

  @override
  String get system => '系统字体';

  @override
  String get systemDefault => '跟随系统字体';

  @override
  String shortcutsCountSummary(int fileManagerCount, int playerCount) {
    return '文件管理 $fileManagerCount 项 · 播放器 $playerCount 项（点击按键可自定义录制）';
  }

  @override
  String get mouseGestures => '鼠标手势与侧键';

  @override
  String get fileManagerShortcuts => '文件管理快捷键';

  @override
  String get playerShortcuts => '播放器快捷键';

  @override
  String get privacySecurityAbout => '隐私、安全与关于';

  @override
  String get crossDeviceConfigSyncImport => '跨设备配置同步（导入 / 导出）';

  @override
  String get exportQrJsonSiteBundle => '生成同步二维码或导出/导入 JSON 站点配置（默认不含密码）';

  @override
  String get runSetupWizardAgain => '重新运行首次启动向导';

  @override
  String get walkThroughThemeSiteSetup => '快速引导配置外观、站点连接与默认播放策略';

  @override
  String get browsing => '浏览体验';

  @override
  String get msg5s => '5 秒';

  @override
  String get msg10sDefault => '10 秒（默认）';

  @override
  String get msg15s => '15 秒';

  @override
  String get msg30s => '30 秒';

  @override
  String get msg60s => '60 秒';

  @override
  String get custom => '自定义秒数…';

  @override
  String get playerGestures => '播放器手势';

  @override
  String doubleTapLeftRightThird(int seconds) {
    return '双击画面左/右 1/3 跳转 ±$seconds秒，中间双击暂停/播放';
  }

  @override
  String get advancedPlaybackTuning => '高级播放与音频调优';

  @override
  String get crossDeviceConfigSyncDetail => '跨设备配置同步（导入 / 导出）';

  @override
  String get newTab => '新建标签页';

  @override
  String get closeTab => '关闭标签页';

  @override
  String get refreshFolder => '刷新目录';

  @override
  String get focusSearch => '聚焦搜索框';

  @override
  String get goToParentFolder => '返回上级目录';

  @override
  String get newFolderButton => '新建文件夹';

  @override
  String get copySelection => '复制选中项';

  @override
  String get cutSelection => '剪切选中项';

  @override
  String get pasteHere => '粘贴到当前目录';

  @override
  String get deleteSelection => '删除选中项';

  @override
  String get selectAllInFolder => '全选当前目录';

  @override
  String get toggleListGridView => '切换列表 / 网格视图';

  @override
  String get toggleSplitViewTooltip => '开启 / 关闭双栏分屏';

  @override
  String get toggleTransferQueue => '打开 / 收起传输队列';

  @override
  String get toggleInspectorPane => '打开 / 收起详情侧栏';

  @override
  String get playPause => '播放 / 暂停';

  @override
  String get toggleFullscreen => '切换全屏';

  @override
  String get seekBackward => '快退（按设定步进）';

  @override
  String get seekForward => '快进（按设定步进）';

  @override
  String get volumeUp => '增大音量';

  @override
  String get volumeDown => '减小音量';

  @override
  String get muteUnmute => '静音 / 取消静音';

  @override
  String get previousEpisodeShortcut => '上一集';

  @override
  String get nextEpisodeShortcut => '下一集';

  @override
  String get decreaseSpeed => '降低倍速';

  @override
  String get increaseSpeed => '提高倍速';

  @override
  String get resetSpeed10x => '恢复 1.0x 原速';

  @override
  String get cycleSubtitleTrack => '切换字幕轨道';

  @override
  String get cycleAspectRatio => '切换画面比例';

  @override
  String get screenBrightness => '调节屏幕亮度';

  @override
  String get mediaVolume => '调节媒体音量';

  @override
  String get disabled => '关闭手势';

  @override
  String get customSeekStepSeconds => '自定义快进 / 快退秒数';

  @override
  String get secondsRangeHint => '步进秒数（1 ~ 300）';

  @override
  String get autoShort => '自动';

  @override
  String noteIsAlsoAssignedTo(String shortcut, String action) {
    return '提示：「$shortcut」同时绑定了「$action」';
  }

  @override
  String get chooseAppCacheDirectory => '选择应用缓存目录';

  @override
  String get setAppCacheDirectory => '设置应用缓存目录';

  @override
  String get localFolderPath => '本地目录路径';

  @override
  String get change => '更改';

  @override
  String get resetToDefault => '恢复默认';

  @override
  String get manageCache => '清理缓存';

  @override
  String get appCacheDirectory => '应用缓存目录';

  @override
  String unifiedCacheForExternalApp(String path) {
    return '统一存放外部应用打开暂存、图片/封面缩略图与预览临时缓存：$path';
  }

  @override
  String stagedFiles(int count) {
    return '暂存文件 $count 项';
  }

  @override
  String dirCaches(int count) {
    return '目录缓存 $count 条';
  }

  @override
  String get artworkCache => '图片/封面缓存';

  @override
  String archiveIndexes(int count) {
    return '压缩包索引 $count 条';
  }

  @override
  String cleared(String summary) {
    return '已清理：$summary';
  }

  @override
  String get manageAppCache => '分类清理应用缓存';

  @override
  String get chooseCacheTypesToClear => '按类型选择要清理的缓存，不会删除站点、收藏、历史与传输任务';

  @override
  String get externalOpenPreviewStaging => '外部打开与预览暂存文件';

  @override
  String filesSummaryCount(int count, String size) {
    return '$count 个文件 · $size';
  }

  @override
  String get directoryListingCache => '目录列表缓存';

  @override
  String cachedDirs(int count, String entries) {
    return '$count 个已缓存目录 · $entries';
  }

  @override
  String get imageCoverThumbnailCache => '图片与封面缩略图缓存';

  @override
  String ramImgsCoversDisk(
    int imageCount,
    String imageSize,
    int coverCount,
    String diskSize,
  ) {
    return '内存 $imageCount 张 ($imageSize) · 封面索引 $coverCount 条 · 磁盘 $diskSize';
  }

  @override
  String get archiveIndexCache => '压缩包与预读索引缓存';

  @override
  String parsedArchiveCentralDirectories(int count) {
    return '$count 个已解析压缩包目录索引';
  }

  @override
  String get clearAll => '全部清理';

  @override
  String get clearing => '清理中…';

  @override
  String get clearSelected => '清理所选';

  @override
  String get playback => '播放与画质';

  @override
  String get subtitlesAudio => '字幕与音频';

  @override
  String get browsingLook => '浏览与外观';

  @override
  String get switchToSoftwareDecodeIf => '遇到特定 10bit/HDR 片源花屏时可切为纯软解';

  @override
  String get pressOkToCycle5s =>
      '按确认键切换：5秒 / 10秒 / 15秒 / 30秒 / 60秒（遥控器左右键与快捷按钮共用）';

  @override
  String get l10nOn => '已开启';

  @override
  String get off => '已关闭';

  @override
  String get mediaOnlyFilterVideoAudio => '仅显示媒体文件（视频 / 音频 / 图片）';

  @override
  String get hidesNfoAssSrtAnd =>
      '开启后自动隐藏 .nfo / .ass / .srt 与海报侧车文件，只保留可浏览的媒体内容';

  @override
  String get showAll => '显示全部';

  @override
  String get pressOkToCycleSystem => '按确认键在跟随系统 / 简体中文 / English 间切换';

  @override
  String get selectivelyClearDirectoryArtworkStaging =>
      '按类型清理目录列表、图片封面、暂存文件与压缩包索引缓存（保留站点配置）';

  @override
  String get manageCacheAction => '清理缓存';

  @override
  String get generateSyncQrOrImport => '生成同步二维码或导入其他设备的站点配置（默认不含密码）';

  @override
  String get l10nSync => '同步配置';

  @override
  String get reOpenTheWelcomeGuide => '重新打开欢迎引导与手机扫码配对流程';

  @override
  String get launch => '打开向导';

  @override
  String get enterAtLeastOneDownload => '请输入至少一条下载链接（每行一条）。';

  @override
  String get noOfflineDownloadToolsAre => '当前 OpenList 服务端未启用可用的离线下载工具。';

  @override
  String submittedCloudOfflineTaskS(int count, String tool) {
    return '已提交 $count 个云端离线下载任务（工具：$tool）';
  }

  @override
  String get addOpenListOfflineDownload => '添加 OpenList 云端离线下载';

  @override
  String get downloadUrlsOnePerLine => '下载链接（每行一条，支持 HTTP / Magnet / ED2K）';

  @override
  String get targetCloudDirectory => '云端保存目录';

  @override
  String get tool => '下载工具';

  @override
  String get none => '无可用工具';

  @override
  String get deletePolicy => '缓存清理策略';

  @override
  String get deleteOnSucceed => '上传成功后删除';

  @override
  String get deleteOnFail => '上传失败时删除';

  @override
  String get neverDelete => '永不删除';

  @override
  String get alwaysDelete => '总是删除';

  @override
  String get submitTask => '提交离线任务';

  @override
  String get pending => '等待中';

  @override
  String get transferStatusRunning => '传输中';

  @override
  String get completed => '已完成';

  @override
  String get failed => '失败';

  @override
  String get cancelled => '已取消';

  @override
  String sLeft(int seconds) {
    return '剩余 $seconds秒';
  }

  @override
  String mSLeft(int minutes, int seconds) {
    return '剩余 $minutes分$seconds秒';
  }

  @override
  String hMLeft(int hours, int minutes) {
    return '剩余 $hours小时$minutes分';
  }

  @override
  String get localTransfersTab => '本地传输';

  @override
  String get offline => '云端离线';

  @override
  String get cloudOffline => '云端离线';

  @override
  String get noTransfersYet => '暂无传输任务';

  @override
  String get downloadsUploadsAndCrossSite => '下载、上传或跨站复制的任务会在此实时显示进度与速率';

  @override
  String get noOfflineDownloadToolsConfigured => '当前 OpenList 未配置离线下载工具';

  @override
  String get accountLacksOfflineDownloadPermission => '当前账号无离线下载权限';

  @override
  String get noCloudOfflineTasksYet => '暂无云端离线下载任务';

  @override
  String get newOfflineTask => '新建离线任务';

  @override
  String get canceled => '已取消';

  @override
  String get offlineStatusDownloading => '下载中';

  @override
  String get retrying => '重试中';

  @override
  String get remove => '删除记录';

  @override
  String couldNotOpen(String name) {
    return '无法调用系统应用打开：$name';
  }

  @override
  String location(String path) {
    return '文件位置：$path';
  }

  @override
  String get pause => '暂停';

  @override
  String get playAction => '播放';

  @override
  String get resume => '继续';

  @override
  String get moreActions => '更多操作';

  @override
  String get openWithSystemApp => '系统直接打开';

  @override
  String get showInFolder => '打开所在位置';

  @override
  String get removeRecord => '删除记录';

  @override
  String get appearance => '外观与语言';

  @override
  String get connectServer => '连接媒体库';

  @override
  String get ready => '准备就绪';

  @override
  String get highPerformanceOpenlistWebdavMedia =>
      '高性能跨平台 OpenList / WebDAV 媒体库客户端';

  @override
  String get skipForNow => '稍后配置，直接跳过';

  @override
  String get skip => '跳过';

  @override
  String get setUpYourAppearanceLanguage =>
      '一分钟完成语言、主题与首个 OpenList / WebDAV 媒体库配置。';

  @override
  String get nextConnectServer => '下一步：连接站点';

  @override
  String get wizardStepBack => '上一步';

  @override
  String get connectYourFirstSite => '连接首个站点';

  @override
  String get later => '暂不添加';

  @override
  String get connectContinue => '连接并继续';

  @override
  String get youReAllSet => '一切准备就绪！';

  @override
  String connectedPasswordStoredInOs(String name) {
    return '已配置站点：$name（密码已由系统密钥库托管）';
  }

  @override
  String connectedPasswordInSessionMemory(String name) {
    return '已配置站点：$name（当前会话内存保护，未检测到系统密钥环）';
  }

  @override
  String get youCanAddOpenlistOr => '随时可在侧栏或顶部“添加站点”配置 OpenList / WebDAV';

  @override
  String get balanced => '均衡推荐';

  @override
  String get high => '高清锐化';

  @override
  String get desktopQuickShortcuts => '桌面效率快捷键';

  @override
  String get ctrlTNewTabCtrl =>
      'Ctrl+T 新建标签页  ·  Ctrl+F 当前目录秒搜  ·  Space 播/停  ·  F 全屏';

  @override
  String get startUsingOrbis => '开始使用 Orbis';

  @override
  String setupWizardStepProgress(int step) {
    return '首次启动向导 · 第 $step / 3 步';
  }

  @override
  String get skipWizard => '跳过向导';

  @override
  String get welcomeToOrbisTv => '欢迎来到客厅大屏影院';

  @override
  String get streamDirectlyFromOpenlistWebdav =>
      '直连你的 OpenList 与 WebDAV 影音库，内置硬件级 Media3 4K HDR 解码与手机扫码配对，无需用遥控器艰难敲网址。';

  @override
  String get nextPairWithPhone => '开始扫码连接媒体库  →';

  @override
  String get pressOkToCycle => '按确认键切换界面语言';

  @override
  String get scanWithPhoneToPush => '手机扫码一键推送 OpenList / WebDAV 站点';

  @override
  String get tvOnboardingPairingSteps =>
      '1. 手机与电视连接同一 Wi-Fi\n2. 微信/系统相机扫描左侧二维码，或浏览器输入下方地址\n3. 输入一次性配对码并提交，电视将自动检测并跳转！';

  @override
  String get enterManually => '改用遥控器手动输入';

  @override
  String get pairLater => '稍后再配对';

  @override
  String connectedTo(String name) {
    return '已连接「$name」';
  }

  @override
  String get orbisTvIsReady => 'Orbis TV 已准备就绪';

  @override
  String get dPadToBrowseOk => '方向键浏览海报墙 · 确认键即刻硬解播放 · 返回键回到上级目录（根目录双击退出）';

  @override
  String get launchMediaLibrary => '立即进入大屏媒体库';

  @override
  String get localOpenlist => '本机 OpenList';

  @override
  String get permissionDeniedThisAccountDoes => '当前账号没有执行该操作的权限（可能是只读账号或受限目录）。';

  @override
  String get anItemWithTheSame => '目标目录已存在同名文件或文件夹，请先重命名后再试。';

  @override
  String get authenticationFailedOrSessionExpired => '身份认证失败或会话已过期，请检查站点账号与密码。';

  @override
  String get thisFolderIsPasswordProtected => '此文件夹受访问密码保护，请输入密码后继续。';

  @override
  String get itemNotFoundItMay => '找不到目标文件或目录，可能已被移动或删除。';

  @override
  String get rateLimitedByServerHttp => '服务端限流（HTTP 429），请稍后重试。';

  @override
  String get thisOperationIsNotSupported => '当前存储协议或服务端不支持此操作。';

  @override
  String get uploadRejectedFileExceedsServer => '上传文件体积超出服务端或反向代理限制（HTTP 413）。';

  @override
  String get uploadTimedOutAtReverse => '上传在反向代理处超时（HTTP 524），建议分批或改用直连地址。';

  @override
  String get webdavServerReturnedHttp500 =>
      'WebDAV 服务端返回 500 错误并拒绝了该操作；若后端为 OpenList，建议改用 OpenList 原生协议连接。';

  @override
  String get networkConnectionFailedOrTimed => '网络连接失败或超时，请检查站点地址与网络状态。';

  @override
  String get operationFailedPleaseRetry => '操作失败，请稍后重试。';

  @override
  String couldNotOpenWithA(String name) {
    return '无法调用系统默认应用打开 $name';
  }

  @override
  String launchingExternalPlayerWithDirect(int count) {
    return '正在透传直链唤起外部播放器（已附带 $count 条外挂轨道）…';
  }

  @override
  String get passingDirectStreamLinkTo => '正在透传直链唤起外部播放器…';

  @override
  String get couldNotLaunchAnExternal => '未能直接唤起外部播放器，你可以复制直链手动打开，或选择其他方式。';

  @override
  String thisStreamRequiresAuthenticationRaw(String protocol) {
    return '该 $protocol 资源需要账号鉴权，直接传裸链接给外部播放器通常会返回 401。';
  }

  @override
  String get thisStreamRequiresCustomHttp => '该资源需要防盗链请求头，直接打开可能返回 403。';

  @override
  String get largeFileExternalOpen => '大文件外部打开确认';

  @override
  String isNonStreamingFilesMust(String name, String size) {
    return '「$name」体积较大（$size）。非音视频文件需要完整下载到本地缓存后才能交由系统软件打开，是否继续？';
  }

  @override
  String get copyLink => '复制直链';

  @override
  String get downloadOpen => '下载并打开';

  @override
  String get openInExternalPlayer => '使用外部播放器打开';

  @override
  String get onDesktopYouCanStream =>
      '桌面端支持通过 Orbis 本机保活代理实时串流（无需下载完整文件，播放期间保持 Orbis 运行即可）。';

  @override
  String get copyDirectUrl => '复制原始链接';

  @override
  String get streamViaLocalProxy => '本机代理串流播放';

  @override
  String get tryDirectAnyway => '仍尝试直链打开';

  @override
  String downloadAndOpenWithSize(String sizeSuffix) {
    return '下载到本地后打开$sizeSuffix';
  }

  @override
  String get couldNotLaunchExternalPlayer => '无法唤起外部播放器，请检查播放器路径设置';

  @override
  String get couldNotLaunchExternalPlayerShort => '无法唤起外部播放器';

  @override
  String cachingSeeTransfersWillOpen(String name) {
    return '正在缓存 $name（详见传输队列），完成后自动打开…';
  }

  @override
  String couldNotOpenInA(String name) {
    return '无法调用系统默认应用打开 $name';
  }

  @override
  String seekBackwardSeconds(Object seconds) {
    return '快退 $seconds 秒';
  }

  @override
  String seekForwardSeconds(Object seconds) {
    return '快进 $seconds 秒';
  }

  @override
  String get resetZoomAction => '重置缩放';

  @override
  String get zoomInAction => '放大';

  @override
  String get zoomOutAction => '缩小';

  @override
  String get downloadImageAction => '下载图片';

  @override
  String get shareImageAction => '外部打开 / 分享';

  @override
  String get media3HwdecAuto => '自动硬解（推荐）';

  @override
  String get media3HwdecSw => '纯软解（FFmpeg）';

  @override
  String get media3HdrAuto => '自动（原生 HDR / 硬件映射）';

  @override
  String get media3HdrForce => '强制开启（SDR / GL 映射）';

  @override
  String get media3HdrSubtitle =>
      '自动：HDR 屏原生直出、Android 12+ 硬件映射、电视芯片 VOP；若 Android 10–11 SDR 老屏画面发灰可切强制 GL 映射';

  @override
  String get media3EngineSummary =>
      'Android 端已统一采用 Media3 + NextLib 原生引擎：硬件直出 4K HDR、原生解码 TrueHD/DTS、内置 libass 特效字幕与实时偏移。';

  @override
  String get androidSubtitlesAutoHint =>
      '外挂字幕自动识别 UTF-8 / GBK / Big5 / Shift-JIS，内封与外挂 .ass 均由内置 libass 原生渲染';

  @override
  String get pressOkToCycleSubtitlePos =>
      '按确认键切换字幕垂直位置（85% / 90% / 95% / 100%）';

  @override
  String get externalPlayerSyncProgressTitle => '外部播放器进度回传';

  @override
  String get externalPlayerSyncProgressSubtitle =>
      '退出外部播放器（MX / Nova / mpv / VLC 等）后自动同步续播进度';

  @override
  String syncedExternalProgress(Object time) {
    return '已同步外部播放进度 $time';
  }

  @override
  String get syncedExternalCompleted => '已同步外部播放完成状态';

  @override
  String get playbackErrorFormatTitle => '当前格式或编码不受内置播放器支持';

  @override
  String get playbackErrorFormatHint =>
      '建议改用外部播放器（如 Kodi / Nova / MX / mpv / VLC）直接打开。';

  @override
  String get playbackErrorNetworkTitle => '媒体加载中断或网络连接异常';

  @override
  String get playbackErrorNetworkHint => '请检查网络或服务连接后重试，也可尝试使用外部播放器打开。';

  @override
  String get anomalyVideoUnsupported => '视频编码不受内置解码器支持，画面可能黑屏';

  @override
  String anomalyVideoUnsupportedCodec(Object codec) {
    return '视频编码（$codec）不受内置解码器支持，画面可能黑屏';
  }

  @override
  String get anomalyAudioUnsupported => '音频编码不受内置解码器支持，可能无声';

  @override
  String anomalyAudioUnsupportedCodec(Object codec) {
    return '音频编码（$codec）不受内置解码器支持，可能无声';
  }

  @override
  String get anomalyVideoNoFirstFrame => '已开始播放但长时间无画面，疑似解码异常';

  @override
  String get anomalyGenericHint => '检测到播放异常，建议转外部播放器观看';

  @override
  String get dismissAction => '忽略';

  @override
  String get uploadFolder => '上传文件夹';

  @override
  String get selectFolderToUpload => '选择要上传的文件夹';

  @override
  String queuedFolderForUpload(Object name) {
    return '已将文件夹「$name」加入上传队列';
  }

  @override
  String get sortOrderTooltip => '排序方式';

  @override
  String get media3BufferSubtitle =>
      'Android Media3 为防 32 位电视内存溢出将缓冲上限锁定为 48 MB';

  @override
  String get subtitleAppearanceTitle => '字幕外观与排版';

  @override
  String get subtitleTextOnlyNote =>
      '缩放与垂直位置仅作用于 SRT / VTT 文本字幕，不影响 libass 特效与蓝光 PGS 原生排版';

  @override
  String get appCacheTitle => '应用缓存';

  @override
  String get appCacheMobileSubtitle => '查看并选择性清理目录缓存、封面图、归档索引与临时预览文件';

  @override
  String get uploadInsufficientSpace => '设备可用存储空间不足，无法暂存所选大文件进行上传';

  @override
  String conflictDialogTitle(Object current, Object total) {
    return '同名文件冲突 ($current / $total)';
  }

  @override
  String conflictExistsSubtitle(Object name) {
    return '目标位置已存在同名项目「$name」';
  }

  @override
  String get conflictSourceLabel => '源文件';

  @override
  String get conflictExistingLabel => '目标已存在';

  @override
  String get conflictFolderOverwriteWarn => '选择替换将覆盖整个目标文件夹及其原有内容';

  @override
  String get conflictSameLocationHint => '源目录与目标目录相同，已禁用覆盖以防损毁源文件';

  @override
  String conflictKeepBothPreview(Object name) {
    return '保留两者将保存为：$name';
  }

  @override
  String conflictApplyToRemaining(Object count) {
    return '对剩余 $count 个冲突全部应用此操作';
  }

  @override
  String get conflictKeepBoth => '保留两者';

  @override
  String get conflictOverwrite => '覆盖';

  @override
  String get conflictReplaceFolder => '替换文件夹';

  @override
  String conflictAllSkipped(int count) {
    return '已跳过全部 $count 个冲突项';
  }

  @override
  String get moveRight => '移动到右栏';

  @override
  String get copyToLeftPane => '复制到左栏';

  @override
  String get moveToLeftPane => '移动到左栏';

  @override
  String get copyToRightPane => '复制到右栏';

  @override
  String get moveToRightPane => '移动到右栏';

  @override
  String get twoFactorRequiredTitle => '两步验证（2FA）';

  @override
  String get twoFactorRequiredError => '该 OpenList 账号需要两步验证，请输入验证器中的 6 位动态码。';

  @override
  String get twoFactorCodeLabel => '2FA 动态验证码';

  @override
  String get twoFactorCodeHint => '请输入 6 位数字验证码';

  @override
  String twoFactorEnterCodePrompt(Object site) {
    return '站点「$site」已开启两步验证或会话已过期，请输入验证器中的 6 位动态码：';
  }

  @override
  String get twoFactorInvalidCode => '验证码错误或已过期，请重新输入。';

  @override
  String get twoFactorVerify => '验证并登录';

  @override
  String get twoFactorVerifying => '正在验证…';

  @override
  String get twoFactorTotpSecretLabel => '自动 2FA 密钥（TOTP Secret，可选）';

  @override
  String get twoFactorTotpSecretHint =>
      'Base32 密钥或 otpauth:// 链接；留空则按需手动输入 6 位码';

  @override
  String get twoFactorFormPrompt => '该账号已开启两步验证，请输入验证器中的 6 位动态码后再测试或保存。';

  @override
  String get reorderSites => '排序';

  @override
  String get doneReordering => '完成';

  @override
  String get dragToReorderSites => '按住右侧手柄拖动可调整站点顺序';

  @override
  String get setAsStartupLocation => '设为启动默认位置';

  @override
  String get startupLocationBadge => '启动页';

  @override
  String startupLocationUpdated(Object name) {
    return '已将「$name」设为启动默认位置';
  }

  @override
  String get externalVolume => '外置存储卷';

  @override
  String get permissionRequiredBadge => '需授权';

  @override
  String get emptySitesHomeSubtitle => '连接 OpenList 或 WebDAV 站点，统一管理云端与本机文件。';

  @override
  String get moveUp => '上移';

  @override
  String get moveDown => '下移';

  @override
  String get startupLocationTitle => '启动默认位置';

  @override
  String get startupModeHome => '文件首页（推荐）';

  @override
  String get startupModeHomeDesc => '每次打开展示本机存储与站点总览';

  @override
  String get startupModeLastVisited => '上次访问的位置';

  @override
  String get startupModeLastVisitedDesc => '自动回到上次浏览的站点与目录';

  @override
  String get startupModeSpecific => '指定位置';

  @override
  String get startupModeSpecificDesc => '每次启动直接进入选定的本机或站点目录';

  @override
  String get startupTargetLabel => '已选启动位置';

  @override
  String get chooseStartupLocation => '选择启动位置';

  @override
  String get startupTargetNotSet => '未选择，点击设定';

  @override
  String storageUsageSummary(Object used, Object total, Object free) {
    return '已用 $used / 共 $total · 可用 $free';
  }

  @override
  String storageUsageAggregated(Object used, Object total, Object count) {
    return '已用 $used / 共 $total（$count 个存储）';
  }

  @override
  String get tvManageSitesSubtitle => '按左右键切换操作：确认切换站点、编辑配置或删除站点';

  @override
  String get tvAddSiteManually => '手动添加站点';

  @override
  String get tvConfirmDeleteSiteTitle => '删除站点';

  @override
  String tvConfirmDeleteSiteBody(Object name) {
    return '确定要删除站点「$name」吗？保存的密码、2FA 会话与本地目录缓存也将一并清除。';
  }

  @override
  String tvPinFocusedItem(Object name) {
    return '收藏「$name」';
  }

  @override
  String tvUnpinFocusedItem(Object name) {
    return '取消收藏「$name」';
  }

  @override
  String tvPinCurrentFolder(Object name) {
    return '收藏当前目录「$name」';
  }

  @override
  String tvUnpinCurrentFolder(Object name) {
    return '取消收藏当前目录「$name」';
  }

  @override
  String get tvRefreshFolderAndCovers => '刷新当前目录与封面';

  @override
  String tvAddedToFavorites(Object name) {
    return '已加入收藏：$name';
  }

  @override
  String tvRemovedFromFavorites(Object name) {
    return '已取消收藏：$name';
  }

  @override
  String get tvFavoritesEmptyHint => '在任意目录卡片上长按确认键（或按遥控器菜单键），或在上方直接收藏当前目录。';

  @override
  String get tvContinueAndFavorites => '继续观看 · 我的收藏';

  @override
  String get tvFormHintLegend => '方向键切换 · 确认键编辑 · 返回键退出编辑';

  @override
  String get tvPressOkToEdit => '按确认键编辑';

  @override
  String get tvPressBackWhenDone => '按返回键完成';

  @override
  String get invalidServerUrl => '请输入有效的 http:// 或 https:// 服务器地址。';

  @override
  String get localFilePathLabel => '本机文件路径';

  @override
  String get siteRemovedBadge => '站点已删除';

  @override
  String get siteRemovedCannotOpen => '该站点已被删除，无法打开。';

  @override
  String get pdfPasswordPromptTitle => '加密 PDF';

  @override
  String get pdfPasswordPromptHint => '输入 PDF 打开密码';

  @override
  String archiveBinaryEntryNotice(Object size) {
    return '二进制文件（$size）无法按纯文本预览。';
  }

  @override
  String get tapToShowControls => '显示播放控制栏';

  @override
  String get qrCodeSemanticLabel => '配置二维码';

  @override
  String get sortAscending => '升序';

  @override
  String get sortDescending => '降序';

  @override
  String get verifyTwoFactorAction => '验证 2FA';

  @override
  String get noSavedAdminPasswordHint => '当前没有可嵌入的已保存管理员密码。';

  @override
  String get tvUnsupportedLocalSiteNotice => '跨设备同步的本机存储收藏无法在电视端打开。';

  @override
  String get editAction => '编辑';

  @override
  String get noOpenListSiteYet => '暂无 OpenList 站点';

  @override
  String get noOpenListSiteOfflineHint => '添加 OpenList 站点后即可在此统一查看和管理云端离线下载任务。';

  @override
  String get noServerSelectedError => '未选择站点';

  @override
  String failedToLoadImage(Object error) {
    return '图片加载失败：$error';
  }

  @override
  String get failedToLoadSubtitle => '字幕加载失败';

  @override
  String get formatPdfDocument => 'PDF 文档';

  @override
  String get formatEpubEbook => 'EPUB 电子书';

  @override
  String get formatArchiveNonZip => '压缩包（非 ZIP）';

  @override
  String get formatBinaryFile => '二进制文件';

  @override
  String get subtitleCodepageAuto => '自动识别（UTF-8 / GBK / Big5）';

  @override
  String get noPlayerAvailable => '暂无可用播放器';

  @override
  String get hardwareDecodingOn => '硬件解码已开启';

  @override
  String get softwareDecodingOn => '软件解码已开启';

  @override
  String get externalSubtitle => '外挂字幕';

  @override
  String trackLabel(Object id) {
    return '轨道 $id';
  }

  @override
  String get anomalyDecoderFallback => '已自动切换至兼容音轨';

  @override
  String anomalyDecoderFallbackCodec(Object codec) {
    return '音频编码（$codec）不受支持，已自动切换至兼容音轨';
  }

  @override
  String anomalyDecoderFallbackTrack(Object codec, Object track) {
    return '音频编码（$codec）不受支持，已自动切换至 $track';
  }

  @override
  String anomalyDecoderFallbackTrackMedia3(Object codec, Object track) {
    return '音频编码（$codec）不受支持，已自动切换至 $track（切换 Media3 可原生解码）';
  }

  @override
  String dragMoveItemsTo(int count, String target) {
    return '移动 $count 项至「$target」';
  }

  @override
  String dragCopyItemsTo(int count, String target) {
    return '复制 $count 项至「$target」';
  }

  @override
  String dragMoveSingleTo(Object target) {
    return '移动至「$target」';
  }

  @override
  String dragCopySingleTo(Object target) {
    return '复制至「$target」';
  }

  @override
  String get dragMoveLabel => '移动';

  @override
  String get dragCannotDropHere => '无法放置到此位置';

  @override
  String get siteActionsTooltip => '站点操作';

  @override
  String get downloadDirectoryTitle => '默认下载目录';

  @override
  String get downloadDirectorySubtitleAsk => '每次下载时询问保存位置';

  @override
  String downloadDirectorySubtitleAuto(Object dir) {
    return '直接保存至：$dir';
  }

  @override
  String get downloadModeAskEveryTime => '每次询问';

  @override
  String get downloadModeDirectSave => '直接保存到默认目录';

  @override
  String get downloadDirChange => '更改目录';

  @override
  String get downloadDirResetDefault => '恢复默认';

  @override
  String downloadDirPlatformDefault(Object dir) {
    return '系统默认（$dir）';
  }

  @override
  String downloadDirFallbackNotice(Object configured, Object fallback) {
    return '默认下载目录「$configured」不可用或无写入权限，已自动回退至「$fallback」。';
  }

  @override
  String get downloadDirNeedAllFilesNotice => '选择应用私有目录外的本机路径需要先授予「所有文件访问权限」。';

  @override
  String get chooseDefaultDownloadFolder => '选择默认下载目录';

  @override
  String get useThisFolder => '使用此目录';

  @override
  String get defaultExternalVideoPlayer => '默认外部视频播放器';

  @override
  String get defaultExternalAudioPlayer => '默认外部音频播放器';

  @override
  String get externalPlayerAskEveryTime => '每次询问（系统选择器）';

  @override
  String get externalPlayerNoAppsFound => '当前设备未检测到兼容的外部播放器。';

  @override
  String externalPlayerUnavailableFallback(Object name) {
    return '原默认外部播放器「$name」不可用，已切换回系统选择。';
  }

  @override
  String get externalPlayerChooseVideo => '选择默认外部视频播放器';

  @override
  String get externalPlayerChooseAudio => '选择默认外部音频播放器';

  @override
  String get externalPlayerDetectedApps => '已安装的兼容播放器';

  @override
  String get markdownSourceView => '源码视图';

  @override
  String get markdownRenderedView => '渲染视图';

  @override
  String get markdownCopyCode => '复制代码';

  @override
  String get markdownCodeCopied => '代码已复制';

  @override
  String markdownRemoteImagesBanner(int count) {
    return '包含 $count 张远程图片';
  }

  @override
  String get markdownLoadRemoteImages => '点击加载';

  @override
  String get markdownLinkCopied => '链接已复制到剪贴板';

  @override
  String get markdownUnsafeLinkBlocked => '已拦截不安全链接';

  @override
  String get dragCancelHint => 'Esc 或右键取消';

  @override
  String get dragHoldCtrlWithCancelHint => '按住 Ctrl 复制 · Esc / 右键取消';

  @override
  String get dragHoldOptionWithCancelHint => '按住 Option 复制 · Esc / 右键取消';

  @override
  String get dragRejectedSelfOrDescendant => '不可移入自身';

  @override
  String get dragRejectedLocalEngineOffline => '本地引擎未启动';

  @override
  String get shortcutUndo => '撤销文件操作';

  @override
  String get shortcutRedo => '重做文件操作';

  @override
  String get dragToResizeSplitPanes => '拖动调整双栏宽度（双击复位）';

  @override
  String get undoAction => '撤回';

  @override
  String get redoAction => '重做';

  @override
  String undoSucceededMove(int count) {
    return '已撤回移动 $count 项';
  }

  @override
  String redoSucceededMove(int count) {
    return '已重做移动 $count 项';
  }

  @override
  String undoSucceededCopy(int count) {
    return '已撤回复制 $count 个文件';
  }

  @override
  String redoSucceededCopy(int count) {
    return '已重做复制 $count 个文件';
  }

  @override
  String undoSucceededRename(Object name) {
    return '已恢复名称「$name」';
  }

  @override
  String redoSucceededRename(Object name) {
    return '已重新命名为「$name」';
  }

  @override
  String undoSucceededCreateFolder(Object name) {
    return '已撤回新建文件夹「$name」';
  }

  @override
  String redoSucceededCreateFolder(Object name) {
    return '已重新创建文件夹「$name」';
  }

  @override
  String createdFolderToast(Object name) {
    return '已新建文件夹「$name」';
  }

  @override
  String renamedItemToast(Object name) {
    return '已重命名为「$name」';
  }

  @override
  String get undoFailedSourceMissing => '无法撤回：原文件或文件夹已不存在';

  @override
  String get redoFailedSourceMissing => '无法重做：源文件或文件夹已不存在';

  @override
  String get undoFailedConflict => '无法撤回：目标位置已存在同名文件';

  @override
  String get redoFailedConflict => '无法重做：目标位置已存在同名文件';

  @override
  String undoFailedFolderNotEmpty(Object name) {
    return '无法撤回：文件夹「$name」已包含内容';
  }

  @override
  String get undoFailedModifiedExternally => '无法撤回复制：副本文件已被外部修改';

  @override
  String get undoFailedPermissionDenied => '无法撤回：目标位置只读或无权限';

  @override
  String undoFailedGeneric(Object error) {
    return '撤回失败：$error';
  }

  @override
  String redoFailedGeneric(Object error) {
    return '重做失败：$error';
  }

  @override
  String get trayShowOrbis => '显示 Orbis';

  @override
  String get trayQuitOrbis => '退出 Orbis';

  @override
  String transferNotificationMultiTitle(int count) {
    return 'Orbis · 正在传输 $count 个任务';
  }

  @override
  String transferNotificationProgress(int count, int percent) {
    return '正在后台传输 $count 项 · $percent%';
  }

  @override
  String transferNotificationRunning(int count) {
    return '正在后台传输 $count 项…';
  }

  @override
  String get operationCancelled => '操作已取消。';

  @override
  String upstreamServerError(int status, String detail) {
    return '服务端返回 HTTP $status：$detail';
  }

  @override
  String rateLimitedRetryAfter(int seconds) {
    return '请求过于频繁（HTTP 429），请 $seconds 秒后重试。';
  }

  @override
  String get databaseError => '本地数据库读写异常，请重试或重启 Orbis。';

  @override
  String ioError(String detail) {
    return '本地文件读写失败：$detail';
  }

  @override
  String get credentialVaultHardware => '系统密钥库（硬件级加密托管）';

  @override
  String get credentialVaultSession => '临时会话内存保护（未检测到系统密钥环）';

  @override
  String get localRootHome => '主目录';

  @override
  String get localRootDesktop => '桌面';

  @override
  String get localRootDownloads => '下载';

  @override
  String get localRootDocuments => '文档';

  @override
  String get localRootInternalStorage => '本机内部存储';

  @override
  String get localRootDcim => '相册 (DCIM)';

  @override
  String get localRootMovies => '视频';

  @override
  String get localRootFilesystem => '根目录 (/)';

  @override
  String get fileTypeVideo => '视频';

  @override
  String get fileTypeAudio => '音频';

  @override
  String get fileTypeImage => '图片';

  @override
  String get fileTypeEpub => '电子书 (EPUB)';

  @override
  String get fileTypeArchive => '压缩包';

  @override
  String get fileTypeText => '文本文档';

  @override
  String get fileTypeOther => '其他文件';

  @override
  String get capServerSearch => '服务端搜索';

  @override
  String get capThumbnails => '缩略图';

  @override
  String get capPagination => '分页';

  @override
  String get connectionReadyWebDav => '通用 WebDAV 就绪';

  @override
  String connectionSupportsFeatures(String features) {
    return '支持 $features';
  }

  @override
  String connectionSuccessSummary(int ms, String summary) {
    return '连接成功（$ms ms）· $summary';
  }

  @override
  String get moveToTrash => '移到回收站';

  @override
  String get deletePermanently => '永久删除';

  @override
  String movedItemsToTrash(int count) {
    return '已将 $count 项移到回收站';
  }

  @override
  String get trashUnavailableTitle => '回收站不可用';

  @override
  String trashUnavailableBody(int count) {
    return '当前存储卷不支持移到回收站。是否改为永久删除选中的 $count 项？此操作不可撤销。';
  }

  @override
  String trashFailedMessage(String detail) {
    return '无法移到回收站：$detail';
  }

  @override
  String dropExternalHereToUpload(String target) {
    return '释放文件或文件夹以上传到 $target';
  }

  @override
  String dropExternalHereToCopy(String target) {
    return '释放文件或文件夹以复制到 $target';
  }

  @override
  String get dropExternalUnsupported => '仅支持将本地文件或文件夹拖入 Orbis';

  @override
  String dropExternalSkippedUnsupported(int count) {
    return '已跳过 $count 个不支持的项目';
  }

  @override
  String get dropExternalReadOnly => '无法将文件拖入此只读位置';

  @override
  String get inboundShareInsufficientStorage => '可用存储空间不足，无法接收分享的文件';

  @override
  String get inboundShareTextNotSupported => 'Orbis 仅支持接收分享的文件，暂不支持纯文本';

  @override
  String inboundShareLocalCopied(int count, String target) {
    return '已将 $count 个分享项保存至 $target';
  }

  @override
  String get checkForUpdates => '检查更新';

  @override
  String get checkForUpdatesSubtitle => '手动检查 GitHub Releases 新版本（无后台遥测）';

  @override
  String get checkingForUpdates => '正在检查更新…';

  @override
  String updateUpToDate(String version) {
    return '当前 Orbis $version 已是最新版本';
  }

  @override
  String get updateAvailableTitle => '发现新版本';

  @override
  String updateAvailableBody(String latest, String current) {
    return '检测到新版本 Orbis $latest（当前：$current）。是否打开 GitHub Releases 查看更新说明？';
  }

  @override
  String get openReleasePage => '打开下载页面';

  @override
  String updateCheckFailed(String detail) {
    return '检查更新失败：$detail';
  }

  @override
  String get startWithLocalFiles => '直接使用本地文件';

  @override
  String get fileReadPermissionDenied => '没有权限读取此文件。';

  @override
  String get fileLockedOrInUse => '文件正被系统或其他程序占用，无法读取。';
}
