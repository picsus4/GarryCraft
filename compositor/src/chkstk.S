/* Stack probe (equivalent of MinGW ___chkstk_ms): touches each 4 KB page of the
   requested area (size in RAX), in order, so that Windows grows the stack. */
        .text
        .globl ___chkstk_ms
___chkstk_ms:
        pushq   %rcx
        pushq   %rax
        cmpq    $0x1000, %rax
        leaq    24(%rsp), %rcx
        jb      2f
1:      subq    $0x1000, %rcx
        orq     $0, (%rcx)
        subq    $0x1000, %rax
        cmpq    $0x1000, %rax
        ja      1b
2:      subq    %rax, %rcx
        orq     $0, (%rcx)
        popq    %rax
        popq    %rcx
        ret
