#include <stdio.h>

typedef struct { int tag; const char *text; } Value;

static int twice_48(int var_907);
static int sum_colon31_go_12(int var_5, int var_6);
static const char *label_3(void);

static Value const constcon_77 = { 1, "seventy-seven" };
static struct { int n; int k; } const constcon_78 = { 2, 3 };

// Prelude.Types:120:1--120:30
static int twice_48(int var_907)
{
    return var_907 * 2;   /* a block comment */
}

static int sum_colon31_go_12(int var_5, int var_6)
{
    // Main:12:5--12:40
    return twice_48(var_5) + var_6 + constcon_78.n;
}

static const char *label_3(void)
{
    return constcon_77.text;
}

int main(void)
{
    printf("%d %s %d\n", sum_colon31_go_12(constcon_78.k, 1), label_3(), constcon_77.tag);
    return 0;
}
