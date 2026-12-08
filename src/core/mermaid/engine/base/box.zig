pub const N = 1;
pub const E = 2;
pub const S = 4;
pub const W = 8;

pub const light = [16]u21{ ' ', '╵', '╶', '└', '╷', '│', '┌', '├', '╴', '┘', '─', '┴', '┐', '┤', '┬', '┼' };
pub const dotted = [16]u21{ ' ', '┊', '╌', '└', '┊', '┊', '┌', '├', '╌', '┘', '╌', '┴', '┐', '┤', '┬', '┼' };
pub const thick = [16]u21{ ' ', '║', '═', '╚', '║', '║', '╔', '╠', '═', '╝', '═', '╩', '╗', '╣', '╦', '╬' };
pub const thick_border = [16]u21{ ' ', '╨', '╞', '└', '╥', '║', '┌', '╞', '╡', '┘', '═', '╨', '┐', '╡', '╥', '┼' };

pub const Corners = [4]u21;
pub const square = Corners{ light[E | S], light[S | W], light[N | W], light[N | E] };
pub const rounded = Corners{ '╭', '╮', '╯', '╰' };

pub const filled_arrow = [4]u21{ '▲', '▶', '▼', '◀' };
pub const open_arrow = [4]u21{ '△', '▷', '▽', '◁' };
