cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME}
  "main.cc"
  "my_application.cc"
  "window_frame.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# Add dependency libraries. Add any application-specific dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)

# Load the system's unwinder, libgcc_s, before any other library.
# libflutter_linux_gtk.so exports an unwinder of its own (_Unwind_*), and
# loaded first it is the one that libraries loaded later find. LuaJIT, which
# a distribution's libmpv may run its built-in scripts on, raises its errors
# through the unwinder and crashes in Flutter's: seen on Arch, in mpv's
# console script. Link options come before the libraries on the link line,
# so libgcc_s is the first library the app needs.
target_link_options(${BINARY_NAME} PRIVATE
  "LINKER:--push-state,--no-as-needed" "-lgcc_s" "LINKER:--pop-state")

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")
