package application

// Core
import "base:runtime"
import "core:log"

// Vendor
import "../../gpu"

// Load prebuilt `.odsp` shader packages on backends that support them.
// Enable with `-define:ODIN_SHADER_PACKAGE=true`.
ODIN_SHADER_PACKAGE :: #config(ODIN_SHADER_PACKAGE, false)

@(private = "file")
shader_errorf :: proc(format: string, args: ..any) {
    log.errorf(format, ..args)
}

@(private = "file")
load_shader_wgsl_source :: proc(
    device: gpu.Device,
    label: string,
    source: string,
    loc := #caller_location,
) -> gpu.Shader_Module {
    ta := context.temp_allocator
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = context.allocator == ta)

    descriptor := gpu.Shader_Module_Descriptor {
        label = label,
    }

    backend := gpu.device_backend(device)

    when ODIN_OS != .JS {
        #partial switch backend {
        case .Vulkan:
            spirv_words, compile_error := gpu.compile_wgsl_to_spirv(source, ta)
            if len(compile_error) > 0 {
                shader_errorf("Shader %s failed to compile:\n%s", label, compile_error)
                return {}
            }
            descriptor.source = gpu.Shader_Source_SPIRV {
                code = spirv_words,
            }
            // Create here: the temp guard releases the words on return.
            return gpu.device_create_shader_module(device, descriptor, loc)

        case .D3D11, .OpenGL, .OpenGLES:
        // These take the WGSL source below.

        case:
            shader_errorf("Shader %s is not supported by the %v backend", label, backend)
            return {}
        }
    }

    descriptor.source = gpu.Shader_Source_WGSL {
        code = source,
    }
    return gpu.device_create_shader_module(device, descriptor, loc)
}

// Loads an example shader module from its `.wgsl` source even when
// ODIN_SHADER_PACKAGE is enabled. Backends whose package path cannot represent
// the shader can choose this WGSL loader explicitly.
@(require_results)
load_shader_wgsl :: proc(
    device: gpu.Device,
    $dir: string,
    $name: string,
    loc := #caller_location,
) -> gpu.Shader_Module {
    // Hand the WGSL source to the backend so reflection metadata (including
    // pipeline-overridable constants) is preserved on Vulkan as well.
    source := #load(dir + name + ".wgsl", string)
    return gpu.device_create_shader_module(
        device,
        {
            label = name,
            source = gpu.Shader_Source_WGSL{code = source},
        },
        loc,
    )
}

// Loads an example shader module from the example directory. Render and compute
// entry points live in the same module; pipelines select them by name.
//
// With ODIN_SHADER_PACKAGE, loads `<dir><name>.odsp` (built ahead of time by
// `wgslc --package`) on backends that support packages. WebGPU packages use
// their WGSL payload through the normal WebGPU path. OpenGL ES / WebGL2 have
// no desktop GL packages, so they keep using the WGSL loader instead, as do
// backends whose package path cannot represent this shader. Otherwise
// `<dir><name>.wgsl` is used: native Vulkan compiles it to SPIR-V here, and the
// other backends receive the WGSL source.
@(require_results)
load_shader :: proc(
    device: gpu.Device,
    $dir: string,
    $name: string,
    loc := #caller_location,
) -> gpu.Shader_Module {
    when ODIN_SHADER_PACKAGE {
        if gpu.device_backend(device) == .OpenGLES {
            return load_shader_wgsl(device, dir, name, loc)
        }
        descriptor := gpu.Shader_Module_Descriptor {
            label = name,
        }
        descriptor.source = gpu.Shader_Source_Package {
            data = #load(dir + name + ".odsp"),
        }
        return gpu.device_create_shader_module(device, descriptor, loc)
    } else {
        source := #load(dir + name + ".wgsl", string)
        return load_shader_wgsl_source(device, name, source, loc)
    }
}
