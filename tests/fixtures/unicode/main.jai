#import "Basic";

// Ünïcödé comment so line starts aren't all ASCII: 日本語 😀
greet :: (name: string) -> string {
    return name;
}

main :: () {
    s := "日本😀"; /*|decl_start*/t := gr/*|call*/eet(s);
    u := "😀😀"; print("% %\n", u, /*|use_t*/t);
}
