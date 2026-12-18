#+private package
package renderer

Vk_Shader :: struct {}

Vk_Pipeline :: struct {}

// TODO: implement pipeline teardown
vk_pipeline_destroy :: proc(dev: Vk_Device, pip: ^Vk_Pipeline) {
    _ = dev
    if pip == nil {
        return
    }
    pip^ = {}
}
