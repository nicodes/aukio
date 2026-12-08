// Aukio: an async runtime for Goose. This is the package entry; it only imports the layers.
//
// frames.goose comes last: it holds one layout anchor per non-generic coroutine (draft 2 in the project's
// upstream notes), so file order inside the package and import order in an application stop mattering.
// Coroutines are top-level `aukio_*` functions because a coroutine inside a namespace generates invalid C
// (draft 1). The operating-system backends are not imported here: an application imports the generated
// `platform/aukio.goose`, which imports exactly one of `aukio.sys.linux`, `aukio.sys.macos` and
// `aukio.sys.windows`.
import .src.types.types;
import .src.core.clock;
import .src.core.tasks;
import .src.core.channel;
import .src.core.net;
import .src.coro.leaves;
import .src.coro.channel;
import .src.coro.net;
import .src.coro.comb;
import .src.frames;
