#import "Basic";

main :: () {
    values: [..]int;
    array_add(*values, 3, 1, 2);
    quick_sort(values, (a: int, b: int) -> int { return a - b; });
    print("%\n", values);
}
