#include "idris2rc2_runtime.h"
#include "memo.h"

int main(void) {
    idris2rc2_rtInit();
    int a = first_byte();
    int b = plus_byte(1);
    idris2rc2_rtFinish();
    return a == 'A' && b == 'B' ? 0 : 1;
}
