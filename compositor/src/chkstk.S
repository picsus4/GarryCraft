/* Sonde de pile (équivalent de ___chkstk_ms de MinGW) : touche chaque page de 4 Ko de la
   zone demandée (taille dans RAX), dans l'ordre, pour que Windows agrandisse la pile. */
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
