.text
.global media_rate
.type media_rate, %function
media_rate:
    mov w8, #44100
    cmp w1, w8
    b.ne passthrough
    ldr w8, [x19, #0x7c]
    cmp w8, #102
    b.ne passthrough
    ldr w8, [x19, #0x6c]
    cmp w8, #2
    b.ne passthrough
    ldr w8, [x19, #0x90]
    movz w9, #0x656d
    movk w9, #0x6964, lsl #16
    cmp w8, w9
    b.ne passthrough
    ldrh w8, [x19, #0x94]
    cmp w8, #97
    b.ne passthrough
    mov w1, #43893
passthrough:
    // Branch from 0x2cc18 to the original AAudio PLT entry at 0x2ca10.
    .inst 0x17ffff7e
.size media_rate, .-media_rate
