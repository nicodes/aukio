// A stand-in for a library built on Aukio (the layout test's middle package). It has a generic coroutine kind
// that is instantiated with the application's task table, a non-generic coroutine that needs a layout anchor,
// and nested combinators written as frame literals, exactly the shapes a real HTTP library would use.
import aukio from "../../..";
import conn;
import frames;
