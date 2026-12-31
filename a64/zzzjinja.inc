# AArch64.  Written by tools/a64/port.py from src/zzzjinja.inc.
# The interpreter for chat templates (D154): what zzzjread.s (the reader) and zzzjwalk.s (the walker) share.

# A value is two words: a tag (the kind in the low byte, a length or count above it) and a payload.
.equ V_UNDEF, 0
.equ V_NONE, 1
.equ V_BOOL, 2                      // payload 0 or 1
.equ V_INT, 3                       // from -2^62 to 2^62-1
.equ V_CLI, 0x100                   // with V_INT: the client's, or computed from one of the client's
.equ V_NUM, 4                       // a number in the letters it was written with: length, address; in front of them its double
.equ V_STR, 5                       // length in bytes, address
.equ V_LIST, 6                      // count, address of the values, 16 bytes each
.equ V_TUPLE, 7
.equ V_MAP, 8                       // count, address of the pairs, 32 bytes each
.equ V_GEN, 9                       // a generator: address of {how many are to come, address of the next}
.equ V_NS, 10                       // a namespace: address of the word that heads its members
.equ V_MACRO, 11                    // address of {node, frame}
.equ V_LOOP, 12                     // address of {values, count, index, 1 when a round came to its end}
.equ V_METH, 13                     // a method that is not called
.equ V_FUNC, 14                     // a function, payload FN_*

# The texts a template makes, and the output (zzzjwalk.s); so many bytes behind each of theirs lies whose it is.
.equ JT_TEXT, 64 << 20
.equ JT_OUT, 32 << 20
.equ JT_SIZE, JT_TEXT+JT_OUT

// A node: 64 bytes.
.equ N_KIND, 0                      // dword
.equ N_POS, 4                       // dword: where in the template
.equ N_NEXT, 8                      // the next of a list
.equ N_A, 16
.equ N_B, 24
.equ N_C, 32
.equ N_D, 40
.equ N_T, 48                        // a constant, or two more words
.equ N_P, 56
.equ N_SIZE, 64

.equ K_CONST, 0
.equ K_NAME, 1                      // A the name
.equ K_ATTR, 2                      // A of what, B, C the letters
.equ K_ITEM, 3                      // A of what, B the index
.equ K_SLICE, 4                     // A, B, C start, stop, step (0 = none)
.equ K_CALL, 5                      // A what, B the arguments, C those with a name, D the method (M_*) when A is K_ATTR
.equ K_FILT, 6                      // A of what, B the filter, C the arguments, D those with a name
.equ K_TEST, 7                      // A of what, B the test, C the arguments
.equ K_NOT, 8
.equ K_NEG, 9
.equ K_POS, 10
.equ K_ADD, 11
.equ K_SUB, 12
.equ K_MUL, 13
.equ K_FDIV, 14
.equ K_MOD, 15
.equ K_CMP, 16                      // A the first, B the list of K_OPND
.equ K_AND, 17
.equ K_OR, 18
.equ K_CAT, 19                      // A the list
.equ K_COND, 20                     // A the test, B then, C else (0 = none)
.equ K_LIST, 21                     // A the list
.equ K_TUPLE, 22
.equ K_DICT, 23                     // A the list of K_PAIR
.equ K_CAPT, 24                     // the text of the block a filter stands at
.equ K_EXPRS, 25                    // (those above are expressions)
.equ K_OPND, 25                     // A the operand, D the comparison (CO_*)
.equ K_PAIR, 26                     // A the key, B the value
.equ K_KW, 27                       // A the value, B the name
.equ K_NSREF, 28                    // A the name, B, C the letters of the member
.equ K_PARAM, 29                    // A the name, B the default (0 = none)
.equ K_ID, 30                       // a name: B, C its letters

.equ S_DATA, 0                      // statements: the text in N_T
.equ S_OUT, 1                       // A
.equ S_IF, 2                        // A the test, B then, C else
.equ S_FOR, 3                       // A the target, B of what, C the body, D else, T the condition
.equ S_SET, 4                       // A the target, B the value
.equ S_SETB, 5                      // A the target, B the filters (0 = none), C the body
.equ S_MACRO, 6                     // A the name, B the parameters, C the body
.equ S_FILB, 7                      // B the filters, C the body
.equ S_BREAK, 8
.equ S_CONT, 9
.equ S_BODY, 10                     // C the body
.equ S_N, 11

.equ CO_EQ, 0
.equ CO_NE, 1
.equ CO_LT, 2
.equ CO_LE, 3
.equ CO_GT, 4
.equ CO_GE, 5
.equ CO_IN, 6
.equ CO_NIN, 7

.equ F_TOJSON, 0
.equ F_LENGTH, 1
.equ F_TRIM, 2
.equ F_STRING, 3
.equ F_JOIN, 4
.equ F_DEFAULT, 5
.equ F_LIST, 6
.equ F_ITEMS, 7
.equ F_REPLACE, 8
.equ F_SELATTR, 9
.equ F_REJATTR, 10
.equ F_SELECT, 11
.equ F_REJECT, 12
.equ F_MAP, 13
.equ F_LOWER, 14
.equ F_UPPER, 15
.equ F_LAST, 16
.equ F_FIRST, 17
.equ F_INT, 18
.equ F_SORT, 19
.equ F_UNIQUE, 20
.equ F_MIN, 21
.equ F_MAX, 22
.equ F_CAPITAL, 23
.equ F_REVERSE, 24
.equ F_TITLE, 25
.equ F_ABS, 26
.equ F_N, 27

.equ M_STRIP, 0
.equ M_LSTRIP, 1
.equ M_RSTRIP, 2
.equ M_STARTS, 3
.equ M_ENDS, 4
.equ M_SPLIT, 5
.equ M_REPLACE, 6
.equ M_ITEMS, 7
.equ M_KEYS, 8
.equ M_VALUES, 9
.equ M_GET, 10
.equ M_CAPITAL, 11
.equ M_UPPER, 12
.equ M_LOWER, 13
.equ M_INDEX, 14
.equ M_COUNT, 15
.equ M_TITLE, 16
.equ M_LINES, 17
.equ M_JOIN, 18
.equ M_NONE, 19
.equ M_N, 20

.equ X_DEF, 0                       // tests
.equ X_UNDEF, 1
.equ X_NONE, 2
.equ X_STRING, 3
.equ X_MAPPING, 4
.equ X_ITER, 5
.equ X_NUMBER, 6
.equ X_INTEGER, 7
.equ X_FLOAT, 8
.equ X_BOOL, 9
.equ X_TRUE, 10
.equ X_FALSE, 11
.equ X_CALLABLE, 12
.equ X_EQ, 13
.equ X_NE, 14
.equ X_IN, 15
.equ X_ODD, 16
.equ X_EVEN, 17
.equ X_LT, 18
.equ X_GT, 19
.equ X_LE, 20
.equ X_GE, 21
.equ X_SAME, 22
.equ X_SEQ, 23
.equ X_N, 24

.equ FN_RANGE, 0
.equ FN_NS, 1
.equ FN_RAISE, 2
.equ FN_NOW, 3
.equ FN_DICT, 4
.equ FN_N, 5
