#import "Basic";
#import "POSIX";

my_local_helper :: () -> int { return 1; }

main :: () {
    value := my_lo/*|typed*/cal_helper();
    print("%\n", va/*|local*/lue);
}
