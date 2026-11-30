#pragma once
// The client is built with NDEBUG; the expressions must still compile and VERIFY must run them.
#define BOOST_ASSERT(expr) ((void)sizeof(!(expr)))
#define BOOST_ASSERT_MSG(expr, msg) ((void)sizeof(!(expr)))
#define BOOST_VERIFY(expr) ((void)(expr))
