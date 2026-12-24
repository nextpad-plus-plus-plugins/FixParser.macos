cmake_minimum_required(VERSION 3.20)
project(FixParser VERSION 1.0.0 LANGUAGES CXX OBJCXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_OBJCXX_STANDARD 17)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_OSX_DEPLOYMENT_TARGET "11.0")
set(CMAKE_OSX_ARCHITECTURES "arm64;x86_64")
if(NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "" FORCE)
endif()

# Host plugin interface + Scintilla (read-only; NO host changes)
set(NPP_MACOS_DIR      "${CMAKE_SOURCE_DIR}/../../notepad-plus-plus-macos")
set(NPP_PLUGIN_INCLUDE "${NPP_MACOS_DIR}/src")
set(SCINTILLA_INCLUDE  "${NPP_MACOS_DIR}/scintilla/include")

# QuickFIX dictionaries are parsed with the system libxml2 (the Windows build
# uses pugixml from vcpkg; nothing is vendored here).
find_package(LibXml2 REQUIRED)

set(CORE_SOURCES
    src/core/DelimiterNormalizer.cpp
    src/core/Dictionary.cpp
    src/core/DictionaryCache.cpp
    src/core/DictionarySelector.cpp
    src/core/FixParser.cpp
    src/core/FixTokenizer.cpp
    src/core/MessageFramer.cpp
    src/core/PrettyPrinter.cpp
    src/ui/FieldRenderer.cpp
)

add_library(FixParser SHARED
    ${CORE_SOURCES}
    src/ui/FixPanelMac.mm
    src/plugin/FixParserPlugin.mm
)
target_include_directories(FixParser PRIVATE
    src/core src/ui ${NPP_PLUGIN_INCLUDE} ${SCINTILLA_INCLUDE})
target_link_libraries(FixParser PRIVATE "-framework Cocoa" LibXml2::LibXml2)
target_compile_options(FixParser PRIVATE
    -Wall -Wno-unused-parameter -fvisibility=hidden
    $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>)
set_target_properties(FixParser PROPERTIES PREFIX "" SUFFIX ".dylib")
target_link_options(FixParser PRIVATE "-Wl,-current_version,${PROJECT_VERSION}")

# Core tests (no Notepad++ types) against the real bundled dictionaries.
enable_testing()
add_executable(fixparser_core_test src/core/CoreTest.cpp ${CORE_SOURCES})
target_include_directories(fixparser_core_test PRIVATE src/core src/ui)
target_link_libraries(fixparser_core_test PRIVATE LibXml2::LibXml2)
add_test(NAME fixparser_core
         COMMAND fixparser_core_test "${CMAKE_SOURCE_DIR}/resources/dictionaries")

set(PLUGIN_INSTALL_DIR "$ENV{HOME}/Library/Application Support/Nextpad++/plugins/FixParser")
install(TARGETS FixParser DESTINATION "${PLUGIN_INSTALL_DIR}")
install(DIRECTORY resources/dictionaries DESTINATION "${PLUGIN_INSTALL_DIR}")
