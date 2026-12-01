#include <stdio.h>

static int add3(int var_907, int var_42, int var_7);
static const char *label(int var_55);

static int add3(int var_907, int var_42, int var_7)
{
    int tmp_3001 = var_907 + var_42;
    /* var_42 in a comment stays */
    return tmp_3001 + var_7;
}

static const char *label(int var_55)
{
    int cmp_91 = var_55 > 0;
    // "var_55" in a line comment stays
    return cmp_91 ? "var_55 is positive" : "var_55 is not";
}

int main(void)
{
    int var_12000 = add3(1, 2, 3);
    loop_77:
    if (var_12000 < 10) { var_12000 += 1; goto loop_77; }
    printf("%d %s %c\n", var_12000, label(var_12000), 'v');
    return 0;
}
