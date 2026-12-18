# try60：把 4.87 GB 的 dyld 共享缓存随系统卷一起放进 userdata 尾部

## 这次改了什么（相对 try59）

| 项 | try59 | try60 |
|---|---|---|
| 系统卷内容 | 1426 文件，无缓存 | 1510 文件，含 `System/Library/Caches/com.apple.dyld/` 全部 83 个缓存文件（5,225,676,800 B，不压缩） |
| 系统卷大小 | 14,800 块（58 MB） | **1,296,000 块（4.94 GB）** |
| 数据卷 | 16,384 块（64 MiB） | **32,768 块（128 MiB）** |
| 合计（写盘范围） | 31,184 块 | **1,328,768 块 = 0x144680（5.06 GiB）** |
| 系统卷交给内核的方式 | 整卷读进内存当 md1 | **不读内存**：注册成 `unit0 / LUN0 / start_lba` 的真实分区，内核自己的 UFS 驱动直读 |
| 挂载 | `apfs_volume=md1` | `apfs_volume=ufs_darwin`（内核侧本来就支持这条） |
| 备份 | 整段读进 loader 内存 | 5 GiB 装不进内存：只把**非全零**的 4 MiB 片拉到 PC，还原时零片按零写回 |

镜像 `Mu-miro-ios-try60.img` 38,174,720 B，卷 `root62c.apfs` sha256
`01d45248e2f3054615af440c74e10e8e377ff0979ae7c6f1214ae4f6c2be5b75`。

## 文件放哪

```
C:\Users\Admin\miro\try60\
    Mu-miro-ios-try60.img
    try60.ps1
    restore.ps1
    kit\b00.bin … b20.bin        21 个包，每包 64×4 MiB（b20 是 18 块）
```

## 跑

```
powershell -ExecutionPolicy Bypass -File C:\Users\Admin\miro\try60\try60.ps1
```

脚本四段：进 loader → `oem diskprobe 144680` → 逐片查零块并只备份非零片 → 21 个包切成 4 MiB 依序
stage → `oem diskwrite end` → `oem run` → 抓日志到 `t60.bin`。

整体时间取决于 USB：5.06 GiB 上行 ≈ 20–60 分钟；备份段先把 1298 片各查一遍（只读、不传数据），
只有非零片才拉回 PC。任何一片读不出来或长度不对，脚本在**写第一块之前**就停，不会留下半套备份。

分片不是整数：1298 片里前 1297 片各 1024 块（4 MiB），最后一片 640 块（2,621,440 B），
`try60.ps1` 与 `restore.ps1` 都按这个长度切/校验。

## 还原

```
powershell -ExecutionPolicy Bypass -File C:\Users\Admin\miro\try60\restore.ps1
```

非零片从 `backup\` 原样写回、零片写零，范围回到 try60 之前。Android 之后若覆盖过一段，也用这条命令修回来。

## 看什么

1. `darwin_ufs: unit 0 from lba … , 1296000 blocks of 4096: the iOS root, read by the kernel itself`
2. `apfs: ufs_darwin mounted on /annibale, read only, in … ms` —— 这条时间若到几十秒，说明 5 GB 卷的目录树在 UFS 上读得慢，仍可继续
3. init 的 19 项检查，重点 `run a program through dyld and the shared cache`
4. `vfs_switch_root` / `exec /sbin/launchd.ios` 之后是否还停在 `initproc failed to start`

## 已知风险（都已算过账）

- **f2fs 会覆盖**：这段在 userdata 里，没缩 f2fs，Android 正常使用时会往这里写。发现 iOS 启动变怪，
  先重跑 try60.ps1 再试；急着还原就跑 restore.ps1。
- **首读慢**：5 GB 卷的地图/目录树第一次要走 loader 的 UFS 通道，`apfs: mounted` 可能几十秒。
- **缓存与系统镜像同版本（已核对）**：dsc 里按模块抽出的 98 个 dylib，其 LC_UUID 全部命中镜像里的
  同名文件（例如 libz.1.dylib 两边都是 5F5D99B7-EDB8-35EA-895D-CC4CAE8BBD1D），说明缓存与 staging39
  是同一个 build。这一点此前只是假设，现在有证据。
