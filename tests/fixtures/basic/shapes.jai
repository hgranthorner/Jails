Rect :: struct {
    w: float;
    h: float;
}

// Area of a rectangle.
// Width times height.
area :: (r: Rect) -> float {
    return r.w * r.h;
}
