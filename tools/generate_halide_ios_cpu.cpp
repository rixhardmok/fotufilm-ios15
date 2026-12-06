// 生成 iOS 15 (arm64) 纯 CPU 离线静态库（不包含 Metal / 模拟器）。
// 目标锁定基础 ARMv8.0-A，以兼容 Apple A9（iPhone SE 1 代）及 iOS 15.0+。

#define FOTUFILM_HALIDE_ENABLED 1
#define FOTUFILM_HALIDE_AOT_GENERATOR 1
#include "../Sources/FotufilmHalide/Pipeline/Cpu.h"
#include "../Sources/FotufilmHalide/Pipeline/NegativeScan.h"
#include "../Sources/FotufilmHalide/Pipeline/Trichromatic.h"
#include "../Sources/FotufilmHalide/Pipeline/Transport.h"

using namespace fotufilm;
using namespace fotufilm::pipelines;

#include <cstdlib>
#include <exception>
#include <filesystem>
#include <iostream>
#include <string>

namespace {

Halide::Target ios_arm64_cpu_target() {
    Halide::Target target;
    target.os = Halide::Target::IOS;
    target.arch = Halide::Target::ARM;
    target.bits = 64;
    target.set_feature(Halide::Target::StrictFloat);
    // 刻意不开启 Metal、Simulator、ARMFp16、ARMDotProd、ARMv81a 等扩展，
    // 保证机器码兼容 Apple A9（ARMv8.0-A）并完全脱离 GPU 依赖。
    return target;
}

int32_t resolve_develop_features() {
    int32_t features =
        FOTUFILM_FRAME_FLARE | FOTUFILM_FRAME_MTF | FOTUFILM_FRAME_MTF_LUMA |
        FOTUFILM_FRAME_HALATION | FOTUFILM_FRAME_COUPLERS |
        FOTUFILM_FRAME_COUPLER_DIFFUSION | FOTUFILM_FRAME_ADJACENCY |
        FOTUFILM_FRAME_GRAIN | FOTUFILM_FRAME_DONOR_LAYER |
        FOTUFILM_FRAME_DIFFUSION | FOTUFILM_FRAME_GRAIN_MOTTLE |
        FOTUFILM_FRAME_PRINT_MTF;

    if (const char *env = std::getenv("FOTUFILM_ABLATE")) {
        const struct {
            const char *name;
            int32_t bit;
        } stages[] = {
            {"flare", FOTUFILM_FRAME_FLARE},
            {"mtf", FOTUFILM_FRAME_MTF | FOTUFILM_FRAME_MTF_LUMA},
            {"halation", FOTUFILM_FRAME_HALATION},
            {"couplers", FOTUFILM_FRAME_COUPLERS},
            {"couplerdiffusion", FOTUFILM_FRAME_COUPLER_DIFFUSION},
            {"adjacency", FOTUFILM_FRAME_ADJACENCY},
            {"grain", FOTUFILM_FRAME_GRAIN},
            {"donor", FOTUFILM_FRAME_DONOR_LAYER},
            {"diffusion", FOTUFILM_FRAME_DIFFUSION},
            {"mottle", FOTUFILM_FRAME_GRAIN_MOTTLE},
            {"printmtf", FOTUFILM_FRAME_PRINT_MTF},
        };
        const std::string list = env;
        for (const auto &stage : stages) {
            if (("," + list + ",").find("," + std::string(stage.name) + ",") != std::string::npos) {
                features &= ~stage.bit;
            }
        }
        std::cout << "Ablating stages: " << list << "\n";
    }
    return features;
}

}  // namespace

int main(int argc, char **argv) {
    if (argc < 2) {
        std::cerr << "usage: generate_halide_ios_cpu OUTPUT_DIRECTORY [--target=HALIDE_TARGET] [--core-only]\n";
        return 2;
    }

    const std::filesystem::path output(argv[1]);
    bool core_only = false;
    Halide::Target target = ios_arm64_cpu_target();

    for (int i = 2; i < argc; ++i) {
        const std::string arg = argv[i];
        if (arg == "--core-only") {
            core_only = true;
        } else if (arg.rfind("--target=", 0) == 0) {
            target = Halide::Target(arg.substr(std::string("--target=").size()));
            if (target.has_feature(Halide::Target::Metal)) {
                std::cerr << "error: CPU-only build refuses Metal feature in target: "
                          << target.to_string() << "\n";
                return 2;
            }
            target.set_feature(Halide::Target::StrictFloat);
        } else {
            std::cerr << "unknown argument: " << arg << "\n";
            return 2;
        }
    }

    std::filesystem::create_directories(output);
    const std::string prefix = "fotufilm_halide_ios_cpu_";
    const Halide::Target no_runtime = target.with_feature(Halide::Target::NoRuntime);
    std::cout << "Halide CPU AOT target: " << target.to_string() << "\n";

    try {
        // 1. 主显影管线（唯一携带 Halide 纯 CPU 运行时的静态库，其余全部设置 NoRuntime）
        {
            const std::string name = prefix + "develop";
            std::cout << "  [1/14] Compiling " << name << "..." << std::flush;
            DevelopPipeline develop(resolve_develop_features(), "_ios_cpu_develop", true);
            develop.compile_aot((output / name).string(), name, /*include_runtime=*/true, target,
                                /*extended_arguments=*/true);
            std::cout << " ok\n";
        }

        // 2-5. 印相 / 扫描输出管线（覆盖正/负片与彩色/黑白 4 种组合）
        struct PrintVariant {
            const char *suffix;
            bool reversal;
            bool monochrome;
        };
        const PrintVariant prints[] = {
            {"print", false, false},
            {"print_reversal", true, false},
            {"print_monochrome", false, true},
            {"print_reversal_monochrome", true, true},
        };
        int step = 2;
        for (const PrintVariant &variant : prints) {
            const std::string name = prefix + variant.suffix;
            std::cout << "  [" << step++ << "/14] Compiling " << name << "..." << std::flush;
            PrintPipeline pipeline(variant.reversal, variant.monochrome,
                                   std::string("_ios_cpu_") + variant.suffix);
            pipeline.compile_aot((output / name).string(), name, /*include_runtime=*/false, target);
            std::cout << " ok\n";
        }

        // 6-7. 无胶片直通管线（彩色与黑白）
        for (const bool monochrome : {false, true}) {
            const std::string name = prefix + (monochrome ? "plain_monochrome" : "plain");
            std::cout << "  [" << step++ << "/14] Compiling " << name << "..." << std::flush;
            PlainPipeline pipeline(monochrome, std::string("_ios_cpu_") + (monochrome ? "plain_monochrome" : "plain"),
                                   /*encode=*/false, /*transfer_shape=*/0);
            pipeline.compile_aot((output / name).string(), name, /*include_runtime=*/false, target);
            std::cout << " ok\n";
        }

        if (core_only) {
            std::cout << "Generated core iOS CPU AOT kernels in " << output << "\n";
            return 0;
        }

        // 8-10. Layered Transport 纯 CPU 管线
        for (const bool scene : {false, true}) {
            const std::string name = prefix + (scene ? "transport_scene" : "transport");
            std::cout << "  [" << step++ << "/14] Compiling " << name << "..." << std::flush;
            TransportPipeline transport(Halide::DeviceAPI::None, scene);
            transport.output.compile_to_static_library((output / name).string(),
                                                       transport.arguments(), name, no_runtime);
            std::cout << " ok\n";
        }
        {
            const std::string name = prefix + "transport_domain";
            std::cout << "  [" << step++ << "/14] Compiling " << name << "..." << std::flush;
            TransportDomainPipeline domain(Halide::DeviceAPI::None);
            domain.output.compile_to_static_library((output / name).string(),
                                                    domain.arguments(), name, no_runtime);
            std::cout << " ok\n";
        }

        // 11-12. 负片扫描转换与准备管线
        {
            const std::string name = prefix + "negative";
            std::cout << "  [" << step++ << "/14] Compiling " << name << "..." << std::flush;
            NegativeScanPipeline negative(Halide::DeviceAPI::None);
            negative.output.compile_to_static_library(
                (output / name).string(), {negative.input, negative.parameters}, name, no_runtime);
            std::cout << " ok\n";
        }
        {
            const std::string name = prefix + "scan_prepare";
            std::cout << "  [" << step++ << "/14] Compiling " << name << "..." << std::flush;
            ScanPreparePipeline scan_prepare;
            scan_prepare.output.compile_to_static_library(
                (output / name).string(),
                {scan_prepare.input, scan_prepare.light, scan_prepare.parameters},
                name, no_runtime);
            std::cout << " ok\n";
        }

        // 13-14. 三色分色扫描管线
        {
            const std::string name = prefix + "trichromatic_layer";
            std::cout << "  [" << step++ << "/14] Compiling " << name << "..." << std::flush;
            TrichromaticLayerPipeline layer;
            layer.output.compile_to_static_library(
                (output / name).string(), {layer.input, layer.parameters}, name, no_runtime);
            std::cout << " ok\n";
        }
        {
            const std::string name = prefix + "trichromatic_merge";
            std::cout << "  [" << step++ << "/14] Compiling " << name << "..." << std::flush;
            TrichromaticMergePipeline merge;
            merge.output.compile_to_static_library(
                (output / name).string(),
                {merge.red, merge.green, merge.blue, merge.parameters}, name, no_runtime);
            std::cout << " ok\n";
        }

        std::cout << "Successfully wrote all 14 iOS CPU AOT kernels to " << output << "\n";
        return 0;
    } catch (const Halide::Error &error) {
        std::cerr << "\nHalide AOT generation error: " << error.what() << "\n";
        return 1;
    } catch (const std::exception &error) {
        std::cerr << "\nError: " << error.what() << "\n";
        return 1;
    }
}
