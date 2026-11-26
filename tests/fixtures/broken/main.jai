#import "Basic";

main :: () {
    x := 1;
    s := "日本😀"; print("% %\n", s, /*|err_start*/undeclared_thing/*|err_end*/);
}
