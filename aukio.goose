// Aukio: an async runtime for Goose. This is the package entry; it only imports the layers.
//
// Coroutines are `aukio::*` (`aukio::sleep`, `aukio::read`). The old top-level `aukio_*` names remain for one release
// as deprecated wrappers (src/coro/deprecated.goose). The operating-system backends are not imported here: an application imports the generated
// `platform/aukio.goose`, which imports exactly one of `aukio.sys.linux`, `aukio.sys.macos` and
// `aukio.sys.windows`.
import .src.types.types;
import .src.time.clock;
import .src.time.wheel;
import .src.time.interval;
import .src.core.state;
import .src.io.source;
import .src.io.arena;
import .src.io.sock;
import .src.sim.net;
import .src.io.net;
import .src.io.os;
import .src.io.fs;
import .src.core.register;
import .src.core.tasks;
import .src.core.leaf;
import .src.sync.sync;
import .src.sim.pipe;
import .src.proc.command;
import .src.proc.pipe;
import .src.proc.process;
import .src.sim.process;
import .src.sim.scripts;
import .src.sim.testing;
import .src.coro.leaves;
import .src.coro.compound;
import .src.coro.channel;
import .src.coro.net;
import .src.coro.source;
import .src.coro.comb;
import .src.coro.process;
import .src.coro.deprecated;
