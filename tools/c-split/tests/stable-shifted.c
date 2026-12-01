#include <stdio.h>

typedef struct { int tag; const char *text; } Value;

static int twice_1048(int var_15907);
static int sum_colon9031_go_912(int var_95, int var_96);
static const char *label_503(void);

static Value const constcon_177 = { 1, "seventy-seven" };
static struct { int n; int k; } const constcon_178 = { 2, 3 };

// Prelude.Types:140:1--140:30
static int twice_1048(int var_15907)
{
    return var_15907 * 2;   /* a block comment */
}

static int sum_colon9031_go_912(int var_95, int var_96)
{
    // Main:19:5--19:40
    return twice_1048(var_95) + var_96 + constcon_178.n;
}

static const char *label_503(void)
{
    return constcon_177.text;
}

int main(void)
{
    printf("%d %s %d\n", sum_colon9031_go_912(constcon_178.k, 1), label_503(), constcon_177.tag);
    return 0;
}
