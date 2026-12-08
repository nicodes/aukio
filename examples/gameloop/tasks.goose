// tasks.goose
var visible = false;
var frames = 0;

fn set_cursor_visible(on: bool) { visible = on; }
fn update_game() { frames += 1; }
fn draw_frame() { print("frame ", frames, " cursor ", visible); }

coro fn blink(period_ms: i64) yield aukio::Waits resume aukio::Event {
    var on = false;
    loop { on = !on; set_cursor_visible(on); aukio_sleep(period_ms); }
}

root struct Tasks { blinks: aukio::Cell<blink>[>..] = [] }
var tasks: Tasks = Tasks { .. };
