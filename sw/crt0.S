# Minimal startup: stack, clear .bss, run main, report through tohost.
    .section .text.init
    .globl _start
_start:
    la    sp, _stack_top
    la    t0, __bss_start
    la    t1, __bss_end
1:  bgeu  t0, t1, 2f
    sw    zero, 0(t0)
    addi  t0, t0, 4
    j     1b
2:  call  main
    la    t0, result
    sw    a0, 0(t0)
    li    t1, 1
    la    t0, tohost
3:  sw    t1, 0(t0)
    j     3b

    .section .data
    .globl result
    .align 2
result: .word 0

    .section .tohost, "aw", @progbits
    .align 6
    .globl tohost
tohost: .word 0
