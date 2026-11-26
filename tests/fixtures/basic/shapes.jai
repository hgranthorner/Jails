Rect :: struct {
    w: float;
    h: float;
}

area :: (r: Rect) -> float {
    return r.w * r.h;
}
