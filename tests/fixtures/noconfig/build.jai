#run {
    set_build_options_dc(.{do_output=false});
    w := compiler_create_workspace("Game");
    options := get_build_options(w);
    options.output_type = .NO_OUTPUT;
    set_build_options(options, w);
    add_build_file("source/game.jai", w);
}

build_helper :: () {}

#import "Basic";
#import "Compiler";
