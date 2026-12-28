package application

// Core
import "base:runtime"
import "core:log"

// Vendor
import "../../gpu"

@(private = "file")
shader_errorf :: proc(format: string, args: ..any) {
    log.errorf(format, ..args)
}

// Loads an example shader module from a single WGSL file in the example
// directory. Both the render stage entry points (`vs_main` / `fs_main`) and
// any compute entry points live in the same module; pipelines select them by
// name.
//
// Native builds compile the WGSL source to SPIR-V for Vulkan, hand it to the
// D3D11 WGSL -> HLSL -> D3DCompile path, or to the GL backend's WGSL -> GLSL
// translator. Browser builds hand the WGSL source to WebGPU, or to the WebGL2
// backend's WGSL -> GLSL ES translator.
@(require_results)
load_shader :: proc(
    device: gpu.Device,
    $dir: string,
    $name: string,
    loc := #caller_location,
) -> gpu.Shader_Module {
    ta := context.temp_allocator
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = context.allocator == ta)

    source := #load(dir + name + ".wgsl", string)
    descriptor := gpu.Shader_Module_Descriptor {
        label = name,
    }

    when ODIN_OS == .JS {
        descriptor.source = gpu.Shader_Source_WGSL {
            code = source,
        }
        return gpu.device_create_shader_module(device, descriptor, loc)
    } else {
        backend := gpu.device_backend(device)
        if backend == .Vulkan {
            spirv_words, compile_error := gpu.compile_wgsl_to_spirv(source, ta)
            if len(compile_error) > 0 {
                shader_errorf("Shader %s failed to compile:\n%s", name, compile_error)
                return {}
            }

            descriptor.source = gpu.Shader_Source_SPIRV {
                code = spirv_words,
            }
            // Create the module before leaving this block: the temp allocator
            // guard releases the words at procedure exit, and the descriptor
            // must stay valid for the create call.
            return gpu.device_create_shader_module(device, descriptor, loc)
        } else if backend == .D3D11 || backend == .OpenGL || backend == .OpenGLES {
            descriptor.source = gpu.Shader_Source_WGSL {
                code = source,
            }
            return gpu.device_create_shader_module(device, descriptor, loc)
        } else {
            shader_errorf("Shader %s is not supported by the %v backend", name, backend)
            return {}
        }
    }
}
