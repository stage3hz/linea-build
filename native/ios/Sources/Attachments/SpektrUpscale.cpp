// XcodeGen compiles the iOS Sources tree. Both platforms use the same generated C++ unit.
// A sparse, Swift-only checkout is allowed. A flag that needs an absent header fails the Swift build.
#if __has_include("../../../shared/spektr/Invizent.cpp")
#include "../../../shared/spektr/Invizent.cpp"
#endif
