#pragma once
#include <memory>
namespace boost {
template <typename T> using scoped_ptr = std::unique_ptr<T>;
}
