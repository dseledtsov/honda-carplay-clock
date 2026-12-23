.text
.global _start
.type _start, %function
_start:
    mov x0, sp
    b honda_start
.size _start, .-_start
