package imgui_renderer

// Core
import "core:log"

// Local
import "../../../gpu"

SHADER_NAME :: "imgui_renderer"

load_shader :: proc(device: gpu.Device, loc := #caller_location) -> gpu.Shader_Module {
    source := #load(SHADER_NAME + ".wgsl", string)
    descriptor := gpu.Shader_Module_Descriptor {
        label = SHADER_NAME,
    }

    when ODIN_OS == .JS {
        // Browser builds hand the WGSL source to WebGPU or let the WebGL2
        // backend translate it to GLSL ES.
        descriptor.source = gpu.Shader_Source_WGSL {
            code = source,
        }
    } else {
        backend := gpu.device_backend(device)
        if backend == .Vulkan {
            spirv_words, compile_error := gpu.compile_wgsl_to_spirv(source, context.allocator)
            if len(compile_error) > 0 {
                log.errorf(
                    "ImGui shader %s failed to compile:\n%s",
                    SHADER_NAME,
                    compile_error,
                    location = loc,
                )
                delete(compile_error, context.allocator)
                return {}
            }
            defer delete(spirv_words, context.allocator)
            descriptor.source = gpu.Shader_Source_SPIRV {
                code = spirv_words,
            }
            return gpu.device_create_shader_module(device, descriptor, loc)
        } else if backend == .D3D11 || backend == .OpenGL || backend == .OpenGLES {
            descriptor.source = gpu.Shader_Source_WGSL {
                code = source,
            }
        } else {
            log.errorf(
                "ImGui shader %s is not supported by the %v backend",
                SHADER_NAME,
                backend,
                location = loc,
            )
            return {}
        }
    }

    return gpu.device_create_shader_module(device, descriptor, loc)
}
