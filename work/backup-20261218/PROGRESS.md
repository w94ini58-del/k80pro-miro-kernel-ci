# HackiOS on REDMI K80 Pro (miro / SM8750) — 进度存档

存档时间：2026-12-18
状态：**离线工作已全部完成，等真机跑 try60（整缓存路线）**

---

## 1. 目标与硬约束

- 目标：K80 Pro（`miro`，SM8750）真机跑起 HackiOS（XNU / iOS 26），最终把 iOS 用户态拉起来（`init` → `switch_root` → `launchd.ios` → SpringBoard）。
- 约束：无 Mac（内核用 GitHub Actions `macos-26` 云编）；**只 `fastboot boot`，不写分区表、不要 root、不缩 f2fs**；APFS 卷埋在 userdata 尾部（方案 2）；**必须保留可还原备份**。

## 2. 一句话结论

启动链本身已经全线打通（loader → 内核 → APFS → switch_root → init），**唯一硬卡点是 dyld 加载系统 dylib**：镜像里的 dylib 是从 dyld 共享缓存里抠出来的碎片，按缓存内固定地址链接，设备上没有共享缓存就必跳未映射内存。
try60 = 把 **5.23 GB 完整 `dyld_shared_cache_arm64e` 塞进系统卷**，让内核映射真缓存。镜像与写盘包全部就绪并已核对，只差上机。

---

## 3. 已验证、可直接复用的链路

1. **内核**：Mu-Silicium 编 `miroPkg` → Android boot v4 镜像。关键修复：`annibale_boot_defaults.h` 的 `adreno8=23` → `0`、`platform_annibale` 加 `.psci_hvc = 1`、IONVRAM 补丁（`ionvram=0`）。
2. **UEFI loader**：clang-14 编，**必须 `EXTRA_CFLAGS="-DDIRECT_PHONE_PLAT -O0"`**（`-O1` 会 fixup out of range）。
3. **架构要点**：内核不读 GPT；分区表由 loader 填进共享内存页（`ufs_shared_pa`），内核按名字 `strcmp` 认领并注册 `/dev/ufs_NAME`；`apfs_volume=DEV` + `apfs_volume_at=DIR` 把卷挂到指定目录（`apfs_volume=ufs_darwin` 是"iOS root 在手机 flash 上"的官方支持路径）。
4. **loader 的 `bootcpu=N`** 是存储能通的前提：内核跑别的核，UEFI 留 core 0 服务存储请求（同核会死等 → 20 s 超时）。

## 4. 最后一次真机结果（t58b，2026-12-17 22:30，`bootcpu=1`）

19 项自检过 17 项：

- ✅ `Hibern8 GPT read-back: LUN 0 error=0 match=1`
- ✅ `write range registered for LUN 0: LBA 128584699..128586747`、`38 reads, 0 errors, 253952 bytes`
- ✅ `mount the persistent data volume on /private/var`、data volume `[ ok ]`
- ✅ `vfs_switch_root` 成功、`exec /sbin/launchd.ios`
- ❌ dyld：`segment '__DATA' vm address out of order`（libSystem.B.dylib）、`libz.1.dylib (missing code signature)`
- ❌ `AnnibaleDisk: published volume 'disk1s3' (Preboot, Role Preboot)` 之后 `libignition: failed to lookup preboot: 25` → pid 1 退出 → `initproc failed to start` panic

附带发现：数据卷只有 8 MiB，被 14 个 plist 写满（`No space left on device`）→ try60 已扩到 128 MiB。

## 5. 离线定根因（决定性证据）

1. 反汇编 `libSystem.B.dylib` 的 `libSystem_initializer`：直接 `bl 0x2a99a3780`（落在本镜像段区间外，属缓存地址空间），`0x2a12e10c` 处用 `movz/movk` 拼出缓存内全局地址。
2. 该文件仅 86,840 B，`__TEXT` 16 KB 里只有 4,933 字节非零，无 `LC_DYLD_INFO`、无 chained fixups、无 `LC_CODE_SIGNATURE`，却有 47 条异常 `SEGMENT_SPLIT_INFO` → 典型"缓存碎片"。
3. 完整缓存在 `/home/user/dsc`：主文件 622,592 B（`dyld_v1` magic）+ `.01`~`.83` 分片，去掉 `.symbols`/`.atlas` 后合计 **5,225,676,800 B**（全部 4 KiB 对齐）。
4. 缓存与镜像同 build（**UUID 证明**）：`/home/user/dsc/auto` 里 98 个模块抽出的 dylib，LC_UUID **98/98** 命中 `staging39` 内同名 Mach-O（例：`libz.1.dylib` 两边都是 `5F5D99B7-EDB8-35EA-895D-CC4CAE8BBD1D`）。
5. 内核侧本来就支持映射真缓存：`/home/user/hk/xnu26/patches/66-osfmk%vm%vm_shared_region.c.patch` 给 `vm_shared_region_slide_page_v3/v5` 加了非 ptrauth 的 plain-pointer 分支。

> 教训：继续给磁盘 dylib 打补丁是死路——`__DATA_CONST` 补 `SG_READ_ONLY` 能过，但接下来必撞段顺序/签名，而且代码本身是缓存碎片，即使全过了也会跳未映射地址。

## 6. try60 方案（整缓存路线）

### 卷布局（在 userdata 尾部）

| 卷 | 块数 | 字节 | 内容 |
|---|---|---|---|
| 系统卷 `annibale`（role 0x0000） | 1,296,000 | 5,308,416,000 | staging39 全量 1510 文件，含 `System/Library/Caches/com.apple.dyld/` 下 83 个缓存文件（**未压缩**，`allocated == size`，可 mmap） |
| 数据卷 `xdata`（role 0x0040） | 32,768 | 134,217,728 | `private/var/{mobile,root,db,tmp,lib,run,logs}` |
| 合计 root62c | 1,328,768 = **0x144680** | 5,442,633,728 | 从 LBA 128,584,656 起 |

### loader 改动（这是本版的核心）

原来两个规模上限，都在 loader 里：

1. `block_disk_probe()` 用 `BS->allocate_pool(blocks*4096)` 一次读整段进内存做备份 → 5 GiB 分配不出来。
   → 超过 `DISK_BACKUP_MAX_BLOCKS 65536`（256 MiB）改走**流式备份**：`oem backupstat N` 判零片、`oem dumpbackup N` + `get_staged` 把非零片拉到 PC、`oem diskrewind` + `diskwrite` 写回。
2. `block_add_ufs_darwin()` 原来把整卷读进内核窗口当 `RAMDisk1`（md1）→ 5 GiB 装不进 6 GiB 窗口（`0x8c0000000..0xa40000000`）。
   → 改成**内核直读的真实分区**（带 unit0 / LUN0 / start_lba，与已验证的 `darwin_var` 同一机制），cmdline 用 `apfs_volume=ufs_darwin` / `root_apfs=ufs_darwin`，不再有 RAMDisk。

新常量：`DARWIN_SYS_BLOCKS 1296000`、`DARWIN_VAR_BLOCKS 32768`、`DISK_BACKUP_MAX_BLOCKS 65536`。
新命令：`oem backupstat N` / `oem dumpbackup N` / `oem diskrewind` / `oem diskstate`。

### try60 cmdline

```
rootdev=md0 adreno8=0 ionvram=0 autounlock=1 cpus=8 mirowdt=80 ufs=2 darwin_ufs=1
apfs_volume=ufs_darwin apfs_volume_at=/annibale root_apfs=ufs_darwin ufs_native=1 bootcpu=1
```

## 7. 上机步骤（Windows，`C:\Users\Admin\miro\try60\`）

镜像与 21 个包按 README 放到该目录后：

```powershell
# 1. 进 Android bootloader（一定用 adb reboot bootloader，不要用 fastboot reboot-bootloader）
C:\Users\Admin\platform-tools\adb.exe reboot bootloader
# 2. 轮询到 product: miro 后 boot 镜像
C:\Users\Admin\platform-tools\fastboot.exe boot Mu-miro-ios-try60.img
# 3. 等到 fastboot devices 出现 xnuloader，然后跑
powershell -ExecutionPolicy Bypass -File C:\Users\Admin\miro\try60\try60.ps1
```

`try60.ps1` 四段：进 loader → `oem diskprobe 144680` → 逐片 `backupstat` 只拉非零片（回复既非 zero 也非 data、或长度不对 → **写任何块前退出**）+ 写 `pieces.txt` → `oem diskrewind` + `oem diskwrite`（判据 "lands in the volume"）→ 21 包本地切 4 MiB 依序 `fastboot stage` → `diskwrite end` + `diskstate` → `oem run` + 等 300 s + 抓日志到 `t60.bin`。

### 判据

1. `the iOS root, read by the kernel itself`（说明走了原生分区而不是 RAMDisk）
2. `apfs: ufs_darwin mounted on /annibale`
3. 19 项里 `run a program through dyld and the shared cache` 转绿 ← **真正的看点**

## 8. 还原（Android 想正常用之前必须做）

userdata 尾部这段在 f2fs 可用区内，**Android 之后写入会覆盖它**；要回到干净状态就跑：

```powershell
powershell -ExecutionPolicy Bypass -File C:\Users\Admin\miro\try60\restore.ps1
```

`diskprobe`/`diskrewind`/`diskwrite` 三步都校验；非零片从 `backup\bkNNNN.bin` 原样写回、零片写零、末片按 640 块（2,621,440 B）生成。
前提：`C:\Users\Admin\miro\try60\backup\` 里的原件还在（try60 第一次跑时生成）。

## 9. 下一步 / 未决

- **未做**：try60 尚未在真机跑过；`backupstat` / `dumpbackup` / `diskrewind` 三条命令与整条流式备份路径只做过源码与二进制级核对。
- **未决**：`libignition: failed to lookup preboot: 25`（Preboot 卷还是 md0 内存骨架）、`libz.1.dylib (missing code signature)` 这两个问题都还没处理，要等 dyld 能起来之后再看。
- **风险**：5.3 GB 走内核原生 UFS 驱动的稳定性（此前只用 69 MB 验证过）；`apfs: ufs_darwin mounted` 可能要几十秒；卷内 1513 块 free 在挂载/Cryptex 阶段够不够。
- 后端百分比：工程加权约 69%，按"能否看到 SpringBoard"算 55–60%，瓶颈在 dyld/用户态 25%、ignition 15%。

## 10. 已排除路线（不要重试）

Linux 源码编完整 XNU ｜ `apt` ｜ LLVM18 ｜ loader `-O1/-O2/-Os` ｜ `oem screenshot` ｜ `rec_secs` ｜ `ufs=0` ｜ `apfs_root_v=1` ｜ ramfs 假设 ｜ `cpus=1` ｜ annsh 冒充 `/sbin/launchd` ｜ `mkapfs.py --plain` 早期误用 ｜ 单容器第二卷当 var（t59）｜ `Applications/` 预放真 .app ｜ `oem diskprobe 0x…`（带 0x 会被截成 0）｜ `ufsdarwin_read` 在 core 0 调 UEFI Block I/O ｜ `allocate_pool` 落在 phys window 外 ｜ md0 里 launchd 权限非 755 ｜ 只补 `staged_system_apps` 不给 `root_apfs` ｜ `blkpg-tool` 运行时加分区 ｜ 写 `super` ｜ 内存版 darwin_var ｜ loader 侧任何"预读缓存/内存媒体"（t63 实测仍 20 s 超时）｜ **继续给磁盘 dylib 打补丁**

## 11. 校验值

| 文件 | 字节 | sha256 |
|---|---|---|
| `Mu-miro-ios-try60.img` | 38,174,720 | `2e4731b0638ad1a9845f7a518e22e7adf18ccf8402602340c9ac737659ff4197` |
| `loader-phone.efi` | 190,976 | `208001a38a582f931f5b1387e2f2a8712b6404318e194ae7b9a8001dac98990c` |
| 内核 `dl36.bcm2837` | 21,478,968 | `cb2bff2f88fb2639e504209b3cf6000d1b09f3fed49b4f6a0f9836d389a600da` |
| `root62c.apfs`（= 写盘总卷） | 5,442,633,728 | `01d45248e2f3054615af440c74e10e8e377ff0979ae7c6f1214ae4f6c2be5b75` |
| `root60.apfs`（系统卷） | 5,308,416,000 | `bfadf27ae11357b6d71dd4b5b2019257638a7bcf768a5207b53dad21fec385b5` |
| `var3.apfs`（数据卷） | 134,217,728 | `6d4455f7727e78d0d2e0d596304f2f3aa52e4fc629078d54375c1f6be8fb007f` |

镜像内嵌 loader 与 `loader/loader-phone.efi` **逐字节相同**；payload 是 gzip（起点 4096，解压 58,821,408 B）；镜像指令流里 4 处 `MOVZ #0xc680 + MOVK #0x13` = 0x13C680 = 1,296,000，证明分卷常量真的编进去了。

## 12. 环境与路径

- 云主机（`env_id=vm`）：Bash 在这；Windows 那台（`client:582478:885578422049760`）只有 PowerShell 与 fastboot。
- 内核源码 `/home/user/hk/xnu`；CI 构建树 `/home/user/hk/xnu26`；loader 源码 `/home/user/hk/xnuloader`；卷工具 `/home/user/k90rel334/hackios-k90-v0.3.4-rpmb.1/hackios-xnu-userland/tools/apfs/`。
- 卷内容源 `/home/user/miroassemble/staging39`（1510 文件）+ `staging_var`；产物 `/home/user/miroassemble/out/`；缓存与抽取 `/home/user/dsc`。
- 内核 CI 仓库 `https://github.com/w94ini58-del/k80pro-miro-kernel-ci`（public，main），token `/home/user/mirobuild/.ghtoken`。
- 原仓库（只读）`https://github.com/fangliyan473-svg/hackios-redmi-k80Pro-miro`。
- 手机 serial `19ebd28b`，Android 17，slot `_a`；日志在 Windows `C:\Users\Admin\miro\logs\t*.bin`。

## 13. 重打卷（万一要重做）

```bash
cd /home/user
python3 /home/user/k90rel334/hackios-k90-v0.3.4-rpmb.1/hackios-xnu-userland/tools/apfs/mkapfs.py -z \
  --plain System/Library/Caches/com.apple.dyld --blocks 1296000 \
  -o /home/user/miroassemble/out/root60.apfs annibale=/home/user/miroassemble/staging39
python3 .../mkapfs.py -z --blocks 32768 \
  -o /home/user/miroassemble/out/var3.apfs xdata=/home/user/miroassemble/staging_var,role=data
cat /home/user/miroassemble/out/root60.apfs /home/user/miroassemble/out/var3.apfs > /home/user/miroassemble/out/root62c.apfs
```

装卷校验：`apfs-tool-Linux-x86_64 {info|ls|cat|stat}`（`stat` 看 `allocated == size` 判断是否被压缩）。
