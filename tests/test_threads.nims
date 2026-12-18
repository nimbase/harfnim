# Sharing fonts between threads must work under plain ARC, whose
# reference counts are not atomic.
switch("mm", "arc")
