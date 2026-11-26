#import "Basic";

SOME_FLAG :: true;

#if OS == .WINDOWS {
    #load "windows_only.jai";
} else {
    #load "other_os.jai";
}

#if !(OS == .WINDOWS) && (OS == .MACOS || OS == .LINUX) {
    #load "unix_only.jai";
}

#if SOME_FLAG {
    #load "flagged.jai"; // Not an OS/CPU condition: always treated as active.
}

main :: () {
    print("% % %\n", platform_na/*|platform*/me(), unix_hel/*|unix*/per(), flagged_hel/*|flagged*/per());
}
