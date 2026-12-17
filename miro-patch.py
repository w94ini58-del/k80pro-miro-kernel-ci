#!/usr/bin/env python3
"""miro（REDMI K80 Pro / SM8650 / Adreno 750）适配补丁，在 xnu26/apply.sh 之后、编译之前跑。

K90(annibale) 是 SM8750 + Adreno 830，hackios 里的 adreno8 寄存器阶梯和
AnnibaleGPU 服务都是照着 830 写的。miro 是 8 Gen 3 + Adreno 750，阶梯第 5 步
在 GPUCC 寄存器回读上原地不动（内核日志最后一行的位置）。这两处都不是启动必需，
先关掉，换取内核能继续走到磁盘/launchd。
"""
import io
import os
import sys


def patch(path, anchor, insert, marker):
    with io.open(path, encoding='utf-8') as f:
        text = f.read()
    if marker in text:
        print('already patched: %s' % path)
        return
    if text.count(anchor) != 1:
        sys.exit('anchor not unique in %s (%d hits)' % (path, text.count(anchor)))
    with io.open(path, 'w', encoding='utf-8') as f:
        f.write(text.replace(anchor, anchor + insert))
    print('patched: %s' % path)


root = sys.argv[1] if len(sys.argv) > 1 else '.'
patch(os.path.join(root, 'xnu/files/bsd/dev/adreno8/adreno8.c'),
      'adreno8_init(void)\n{\n',
      '\t/* miro: this stepper drives the Adreno 830; skip it on the 750 */\n'
      '\tadreno8_init_done = true;\n\treturn;\n',
      'skip it on the 750')
patch(os.path.join(root, 'xnu/files/iokit/Kernel/AnnibaleGPU.cpp'),
      'AnnibaleGPUStart(void)\n{\n',
      '\treturn false;\t/* miro: no Adreno 830 service on this phone */\n',
      'no Adreno 830 service')

# ---- 观测补丁（mode=log 或 all 都打）：把 SMP 启动的每一步打到控制台 --------------------
patch(os.path.join(root, 'xnu/files/osfmk/arm64/psci_smp.c'),
      '\tos_atomic_store(&psci_smp_cpu_stage[cpu], PSCI_SMP_CPU_ASKED, release);',
      '\tprintf("miro: CPU_ON cpu %d mpidr %#x entry %#llx hvc %u\\n", cpu, (unsigned)phys_id,\n'
      '\t    (unsigned long long)entry, (unsigned)psci_smp_hvc);\n',
      'miro: CPU_ON cpu ')
patch(os.path.join(root, 'xnu/files/osfmk/arm64/psci_smp.c'),
      '\tstatus = psci_call(PSCI_CPU_ON, phys_id, entry, 0);\n',
      '\tprintf("miro: CPU_ON returned %lld\\n", (long long)status);\n',
      'miro: CPU_ON returned')
patch(os.path.join(root, 'xnu/files/iokit/Kernel/GenericARMPE.cpp'),
      '\t\tcpus[master_cpu]->run();\n',
      '\t\tIOLog("miro: running master cpu %u, %u cores registered\\n", master_cpu, count);\n',
      'miro: running master cpu')
patch(os.path.join(root, 'xnu/files/iokit/Kernel/GenericARMPE.cpp'),
      '\t\t\t\tif (later != 0 && ml_get_topology_info()->cpus[number].l2_access_penalty != 0) {\n'
      '\t\t\t\t\tcontinue;\n'
      '\t\t\t\t}\n',
      '\t\t\t\tIOLog("miro: running cpu %u\\n", number);\n',
      'miro: running cpu ')
patch(os.path.join(root, 'xnu/files/iokit/Kernel/GenericARMPE.cpp'),
      '\t\t\t\tcpus[number]->run();\n',
      '\t\t\t\tIOLog("miro: running cpu %u\\n", number);\n',
      'miro: running cpu ')

# ---- miro：IONVRAM（Apple 的 NVRAM 服务）在这里起不来 --------------------------------
# 真机日志停在 IONVRAM.cpp:start:1447 的 DEBUG_ALWAYS("...") 之后，即 IODTNVRAM::start()
# 一进门就卡住（super::start 里等一个永远不来的东西）。K80 Pro 没有 Apple 的 nvram 分区，
# 这个服务对本机没有意义，用 boot-arg ionvram=0 直接短路，让启动继续往后走。
# 注意：IONVRAM.cpp 是 Apple 原树里的文件（apply.sh 铺到 xnu-src/xnu-12377.121.6/），
# 不在 xnu/files/ 覆盖层里，所以这里直接改源码树。
import glob as _glob
_c = _glob.glob(os.path.join(root, 'xnu-src', '*', 'iokit', 'Kernel', 'IONVRAM.cpp'))
if _c:
    patch(_c[0],
          'IODTNVRAM::start(IOService *provider)\n{\n\tOSSharedPtr<OSNumber> version;\n\n'
          '\tDEBUG_ALWAYS("...\\n");\n\n',
          '\tint miro_skip_nvram = 0;\n'
          '\tif (PE_parse_boot_argn("ionvram", &miro_skip_nvram, sizeof(miro_skip_nvram)) && miro_skip_nvram == 0) {\n'
          '\t\tIOLog("miro: IODTNVRAM::start bypassed (ionvram=0)\\n");\n'
          '\t\treturn false;\n'
          '\t}\n\n',
          'IODTNVRAM::start bypassed')
    print('miro-patch: IONVRAM bypass ->', _c[0])
else:
    print('miro-patch: IONVRAM.cpp not found (xnu-src/*/iokit/Kernel)')
