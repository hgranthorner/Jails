#import "Basic";

main :: () {
    x := 1;
    print("%\n", /*|err_start*/undeclared_thing/*|err_end*/);
}
