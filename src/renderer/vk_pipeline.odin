#+private package
package renderer

Vk_Shader :: struct {}

Vk_Pipeline :: struct {}

// TODO: implement pipeline teardown
vk_pipeline_destroy :: proc(pip: ^Vk_Pipeline, dev: Vk_Device) {
    _ = dev
    if pip == nil {
        return
    }
    pip^ = {}
}
