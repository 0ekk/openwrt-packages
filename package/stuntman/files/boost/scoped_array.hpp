#pragma once
#include <memory>
namespace boost {
template <typename T> using scoped_array = std::unique_ptr<T[]>;
}
