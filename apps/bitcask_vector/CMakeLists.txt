cmake_minimum_required(VERSION 3.20)
# 只有本地嵌入 NIF（priv/bitcask_llama.so）走 CMake；C 只为 ggml / llama.cpp 自己的 C 源。
project(bitcask_vector C CXX)

# ---------------------------------------------------------------------------
# bitcask_vector 的原生部分：本地嵌入 NIF（priv/bitcask_llama.so）+ vendored llama.cpp。
#
# 向量拆分前这一段在 apps/bitcask/CMakeLists.txt 的 BITCASK_WITH_LLAMA 一节，与核心
# NIF 同一个构建树（_build/cmake）。拆出来之后是**独立的 CMake 工程**：
#   * 构建树 $REBAR_ROOT_DIR/_build/cmake-vector（rebar.config 的 hook），与核心的
#     _build/cmake 互不影响——核心重配置不会把 ggml 重编一遍，反之亦然；
#   * llama.cpp 子模块在本应用目录下（third_party/llama.cpp），跟着应用走；
#   * 不链接 libbitcask 的任何 target（拆分前也不链接）。
#
# 只有 rebar.config 的 hook 在 BITCASK_WITH_LLAMA=1 时才会配置 / 构建本工程；
# 不开的话 bitcask_vector 是纯 Erlang 应用（HTTP provider、embedder 进程 / 池照常可用），
# bitcask_llama_nifs 加载失败但不拖垮模块（见 bitcask_llama_nifs 的 on_load 注释）。
# ---------------------------------------------------------------------------

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

if(NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "" FORCE)
endif()

list(APPEND CMAKE_MODULE_PATH "${CMAKE_SOURCE_DIR}/cmake")
find_package(Erlang REQUIRED)

# NIF 与 vendored 共享库都直接输出进 priv/。
set(BITCASK_PRIV_DIR "${CMAKE_SOURCE_DIR}/priv")
file(MAKE_DIRECTORY "${BITCASK_PRIV_DIR}")

# ---------------------------------------------------------------------------
# llama.cpp — git submodule at third_party/llama.cpp（tag v1.1.1）。
#
# v1.0.0 → v1.1.1（随向量拆分一起升）：llama_batch / llama_batch_init /
# llama_decode / llama_encode 标为 DEPRECATED，换成 llama_batch_ext_* +
# llama_process(ctx, LLAMA_PROCESS_TYPE_{ENCODE,DECODE}, batch)——nif_llama.cpp 已改用
# 新接口；构建开关（LLAMA_BUILD_* / GGML_*）名字与语义未变，LLAMA_CURL 已被上游标为
# 废弃（设了只会多一条 deprecation warning），不再设。
# ---------------------------------------------------------------------------
if(NOT EXISTS "${CMAKE_SOURCE_DIR}/third_party/llama.cpp/CMakeLists.txt")
    message(FATAL_ERROR
        "third_party/llama.cpp 是空的。先拉子模块（在仓库根目录）：\n"
        "  git submodule update --init apps/bitcask_vector/third_party/llama.cpp")
endif()

# ⚠️ 这三个开关是**一组**，缺一个就没有意义（ggml 自己也会检查：
#    ALL_VARIANTS 没有 BACKEND_DL 是 FATAL_ERROR）：
#      GGML_NATIVE=OFF + GGML_BACKEND_DL=ON + GGML_CPU_ALL_VARIANTS=ON
#    GGML_NATIVE 默认 ON，会按**构建机**的指令集编译，产物在老 CPU 上是
#    SIGILL 当场崩，不是降速——而 BEAM 里一个 SIGILL 就是整个 node 没了。
set(GGML_NATIVE            OFF CACHE BOOL "" FORCE)
set(GGML_BACKEND_DL        ON  CACHE BOOL "" FORCE)
set(GGML_CPU_ALL_VARIANTS  ON  CACHE BOOL "" FORCE)

# ⚠️ BUILD_SHARED_LIBS 是**必须**的，不是偏好：GGML_BACKEND_DL 要求
#    ggml-base 是共享库，运行时 dlopen 进来的变体要回头解析它的注册表符号。
#    本工程只有 llama.cpp 这一个依赖，不必像拆分前那样用完再收回去。
set(BUILD_SHARED_LIBS      ON  CACHE BOOL "" FORCE)

# 只要推理内核。COMMON 是 Jinja 模板那一层（chat/tool 方言），嵌入用不上；
# 关掉省掉 arg/download/console/sampling 一整串。
# ⚠️ 前两个默认值会破坏离线构建：LLAMA_USE_PREBUILT_UI 会在构建期从 HF
#    Bucket **下载** Web UI，LLAMA_OPENSSL 会 find_package(OpenSSL)。
#    LLAMA_CONNECT（v1.1 新增，默认 OFF）会下载预编译二进制，显式关死。
set(LLAMA_BUILD_COMMON     OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TESTS      OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TOOLS      OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_EXAMPLES   OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_SERVER     OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_APP        OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_UI         OFF CACHE BOOL "" FORCE)
set(LLAMA_USE_PREBUILT_UI  OFF CACHE BOOL "" FORCE)
set(LLAMA_CONNECT          OFF CACHE BOOL "" FORCE)
set(LLAMA_OPENSSL          OFF CACHE BOOL "" FORCE)

# ---------------------------------------------------------------------------
# GPU 后端：CUDA（NVIDIA）
#
# BITCASK_LLAMA_CUDA = AUTO（默认）| ON | OFF
#   AUTO — 找得到 CUDA Toolkit 就开，找不到就静静地只用 CPU（但会打一条
#          STATUS 说明，别让"没用上卡"变成无声的事）。
#   ON   — 硬要求，找不到 Toolkit 直接 FATAL_ERROR。CI / 发布构建用这个：
#          AUTO 在缺 toolkit 的机器上会**悄悄**产出一个纯 CPU 的包，而那种
#          包与 GPU 包长得一模一样。
#   OFF  — 不编。
#
# rebar3 构建时由环境变量 BITCASK_LLAMA_CUDA 传进来（见 rebar.config）。
#
# bitcask 是跑在服务器上的产品，取舍是**性能优先，体积不是约束**，所以：
#   * 默认 AUTO 而不是 OFF——有卡就用上；
#   * CUDA 架构列表用 ggml 的默认值（GGML_NATIVE=OFF 时它给的是
#     50/61/70/75/80-virtual + 86/89-real + 90-virtual + Blackwell，覆盖
#     Maxwell 到 Blackwell 的一整条线），不收窄成 native。产物大得多，但
#     "换一台机器就 SIGILL / 没有可用 kernel"这类事不会发生。
#     要收窄自己设 -DCMAKE_CUDA_ARCHITECTURES=89-real 之类。
#
# ⚠️ **GGML_STATIC 不能用**（试过）：它在 ggml/src/CMakeLists.txt 加的是
#    全局 `add_link_options(-static)`，与我们必须开的 BUILD_SHARED_LIBS=ON
#    直接冲突。所以 libggml-cuda.so 是**动态**链 cudart / cublas /
#    cublasLt 的，目标机上必须有这三个 .so —— 见 cpp/llama/CMakeLists.txt
#    里把它们平铺进 priv/ 的那一段。
# ---------------------------------------------------------------------------
set(BITCASK_LLAMA_CUDA "AUTO" CACHE STRING
    "CUDA backend for the local embedder: AUTO | ON | OFF")
set_property(CACHE BITCASK_LLAMA_CUDA PROPERTY STRINGS AUTO ON OFF)
string(TOUPPER "${BITCASK_LLAMA_CUDA}" _bitcask_cuda_mode)

if(_bitcask_cuda_mode STREQUAL "AUTO" OR _bitcask_cuda_mode STREQUAL "ON")
    # 自己先找一遍，**不要**等 ggml 那边 find_package 失败——它那条路的表现
    # 是"GGML_CUDA=ON 但 ggml-cuda target 根本没建出来"，构建全绿、跑起来
    # 没有 GPU 后端，正是本文件到处在防的那种静默失败。
    find_package(CUDAToolkit QUIET)
    if(CUDAToolkit_FOUND)
        set(GGML_CUDA ON CACHE BOOL "" FORCE)
        set(BITCASK_LLAMA_CUDA_ENABLED ON)
        message(STATUS
            "bitcask_llama: CUDA backend ON (CUDA Toolkit ${CUDAToolkit_VERSION} "
            "at ${CUDAToolkit_LIBRARY_ROOT})")
    elseif(_bitcask_cuda_mode STREQUAL "ON")
        message(FATAL_ERROR
            "BITCASK_LLAMA_CUDA=ON 但找不到 CUDA Toolkit。\n"
            "装上 toolkit（nvcc + cublas 开发包），或者设 "
            "BITCASK_LLAMA_CUDA=OFF / AUTO。\n"
            "先跑 scripts/detect-llama-backends.sh 看这台机器缺什么。")
    else()
        set(GGML_CUDA OFF CACHE BOOL "" FORCE)
        message(STATUS
            "bitcask_llama: CUDA backend OFF (AUTO: no CUDA Toolkit found). "
            "CPU only -- run scripts/detect-llama-backends.sh to see why.")
    endif()
else()
    set(GGML_CUDA OFF CACHE BOOL "" FORCE)
endif()

# ---------------------------------------------------------------------------
# GPU 后端：Vulkan（非 NVIDIA 卡的路，AMD / Intel / 以及 NVIDIA 也能跑）
#
# BITCASK_LLAMA_VULKAN = AUTO（默认）| ON | OFF，语义与 CUDA 那组一致；rebar3 构建
# 时由环境变量 BITCASK_LLAMA_VULKAN 传进来。
#
# ⚠️ **AUTO 必须把两个依赖都确认到位再开。** ggml-vulkan 的 CMakeLists 里
#    那两句都是 REQUIRED：
#        find_package(Vulkan COMPONENTS glslc REQUIRED)
#        find_package(SPIRV-Headers CONFIG REQUIRED)
#    只探到其中一个就把 GGML_VULKAN 打开的话，AUTO 会**直接把构建炸掉**
#    ——而 AUTO 的全部意义就是"没有就安静地不编"。
#
# 与 CUDA 同时开是允许的，而且是有意义的（一台机器可能既有 N 卡又有核显）。
# ⚠️ 但两个后端会**各自枚举同一张物理卡**，运行期必须显式选设备，不能让
#    llama 按 devices=NULL 把同一张卡当成两张去切分 —— 见
#    cpp/llama/nif_llama.cpp 的 select_devices()。
# ---------------------------------------------------------------------------
set(BITCASK_LLAMA_VULKAN "AUTO" CACHE STRING
    "Vulkan backend for the local embedder: AUTO | ON | OFF")
set_property(CACHE BITCASK_LLAMA_VULKAN PROPERTY STRINGS AUTO ON OFF)
string(TOUPPER "${BITCASK_LLAMA_VULKAN}" _bitcask_vk_mode)

if(_bitcask_vk_mode STREQUAL "AUTO" OR _bitcask_vk_mode STREQUAL "ON")
    if(DEFINED ENV{VULKAN_SDK})
        list(APPEND CMAKE_PREFIX_PATH "$ENV{VULKAN_SDK}")
    endif()
    find_package(Vulkan QUIET COMPONENTS glslc)
    find_package(SPIRV-Headers QUIET CONFIG)

    set(_vk_missing "")
    if(NOT Vulkan_FOUND)
        list(APPEND _vk_missing "Vulkan loader/headers")
    endif()
    if(NOT Vulkan_glslc_FOUND)
        list(APPEND _vk_missing "glslc (shaderc)")
    endif()
    if(NOT SPIRV-Headers_FOUND)
        list(APPEND _vk_missing "SPIRV-Headers")
    endif()

    if(NOT _vk_missing)
        set(GGML_VULKAN ON CACHE BOOL "" FORCE)
        set(BITCASK_LLAMA_VULKAN_ENABLED ON)
        message(STATUS "bitcask_llama: Vulkan backend ON (glslc at ${Vulkan_GLSLC_EXECUTABLE})")
    elseif(_bitcask_vk_mode STREQUAL "ON")
        string(REPLACE ";" ", " _vk_missing_str "${_vk_missing}")
        message(FATAL_ERROR
            "BITCASK_LLAMA_VULKAN=ON 但缺：${_vk_missing_str}\n"
            "装 Vulkan SDK（或发行版的 vulkan-headers / shaderc /"
            " spirv-headers 开发包），或设 BITCASK_LLAMA_VULKAN=OFF / AUTO。\n"
            "先跑 scripts/detect-llama-backends.sh 看这台机器缺什么。")
    else()
        set(GGML_VULKAN OFF CACHE BOOL "" FORCE)
        string(REPLACE ";" ", " _vk_missing_str "${_vk_missing}")
        message(STATUS
            "bitcask_llama: Vulkan backend OFF (AUTO: missing ${_vk_missing_str})")
    endif()
else()
    set(GGML_VULKAN OFF CACHE BOOL "" FORCE)
endif()

if(NOT BITCASK_LLAMA_CUDA_ENABLED AND NOT BITCASK_LLAMA_VULKAN_ENABLED)
    message(STATUS
        "bitcask_llama: no GPU backend will be built -- CPU only. "
        "Run scripts/detect-llama-backends.sh to see what this machine is missing.")
endif()

# llama.cpp 的源码按 C++17 写（`u8"..."` 字面量在 C++20 起是 char8_t），本工程
# 全局就是 17，不用像拆分前嵌在核心的 C++23 工程里那样临时收窄再还回去。
add_subdirectory("${CMAKE_SOURCE_DIR}/third_party/llama.cpp"
                 "${CMAKE_BINARY_DIR}/llama-build" EXCLUDE_FROM_ALL)

add_subdirectory(cpp/llama)

message(STATUS "bitcask_vector: ERTS ${Erlang_ERTS_VERSION}, headers at ${Erlang_INCLUDE_DIR}")
