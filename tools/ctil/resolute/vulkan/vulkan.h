/* vulkan.h - the vulkan resolute: Vulkan commands as host interfaces.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Each define-vk-host of src/isa/vk/host.lisp is declared here. Handles
 * and pointers are passed as uint64_t (a pointer is the host address of a
 * struct the description built in its arena, src/isa/vk/arena.lisp);
 * enums, flags and VkBool32 as uint32_t; a VkResult comes back as int32_t.
 * vulkan.c implements them on the Vulkan loader. This header does not
 * include <vulkan/vulkan.h>: the generated C needs only the declarations.
 */
#ifndef CTIL_VULKAN_H
#define CTIL_VULKAN_H

#include <stdint.h>

#include "ctilrt.h"

/* the host address of the arena's bytes (src/isa/vk/arena.lisp) */
uint64_t CTIL_N(host_vk_arena_base)(uint8_t *bytes);

/* commands (src/isa/vk/host.lisp) */
void CTIL_N(host_vk_cmd_set_viewport)(uint64_t command_buffer, uint32_t first_viewport,
	uint32_t viewport_count, uint64_t p_viewports);
void CTIL_N(host_vk_cmd_set_scissor)(uint64_t command_buffer, uint32_t first_scissor,
	uint32_t scissor_count, uint64_t p_scissors);
void CTIL_N(host_vk_cmd_set_depth_test_enable)(uint64_t command_buffer, uint32_t depth_test_enable);
void CTIL_N(host_vk_cmd_set_depth_write_enable)(uint64_t command_buffer, uint32_t depth_write_enable);
void CTIL_N(host_vk_cmd_set_depth_compare_op)(uint64_t command_buffer, uint32_t depth_compare_op);
void CTIL_N(host_vk_cmd_set_cull_mode)(uint64_t command_buffer, uint32_t cull_mode);
void CTIL_N(host_vk_cmd_set_front_face)(uint64_t command_buffer, uint32_t front_face);
void CTIL_N(host_vk_cmd_set_stencil_reference)(uint64_t command_buffer, uint32_t face_mask,
	uint32_t reference);
void CTIL_N(host_vk_cmd_set_blend_constants)(uint64_t command_buffer, uint64_t blend_constants);
void CTIL_N(host_vk_cmd_set_color_blend_equation_ext)(uint64_t command_buffer,
	uint32_t first_attachment, uint32_t attachment_count, uint64_t p_color_blend_equations);
void CTIL_N(host_vk_cmd_bind_pipeline)(uint64_t command_buffer, uint32_t pipeline_bind_point,
	uint64_t pipeline);
void CTIL_N(host_vk_cmd_bind_vertex_buffers)(uint64_t command_buffer, uint32_t first_binding,
	uint32_t binding_count, uint64_t p_buffers, uint64_t p_offsets);
void CTIL_N(host_vk_cmd_bind_index_buffer)(uint64_t command_buffer, uint64_t buffer, uint64_t offset,
	uint32_t index_type);
void CTIL_N(host_vk_cmd_begin_rendering)(uint64_t command_buffer, uint64_t p_rendering_info);
void CTIL_N(host_vk_cmd_end_rendering)(uint64_t command_buffer);
void CTIL_N(host_vk_cmd_draw)(uint64_t command_buffer, uint32_t vertex_count, uint32_t instance_count,
	uint32_t first_vertex, uint32_t first_instance);
void CTIL_N(host_vk_cmd_draw_indexed)(uint64_t command_buffer, uint32_t index_count,
	uint32_t instance_count, uint32_t first_index, int32_t vertex_offset, uint32_t first_instance);
void CTIL_N(host_vk_cmd_clear_attachments)(uint64_t command_buffer, uint32_t attachment_count,
	uint64_t p_attachments, uint32_t rect_count, uint64_t p_rects);
int32_t CTIL_N(host_vk_create_shader_module)(uint64_t device, uint64_t p_create_info, uint64_t p_allocator,
	uint64_t p_shader_module);
void CTIL_N(host_vk_destroy_shader_module)(uint64_t device, uint64_t shader_module, uint64_t p_allocator);
void CTIL_N(host_vk_destroy_pipeline)(uint64_t device, uint64_t pipeline, uint64_t p_allocator);
int32_t CTIL_N(host_vk_create_graphics_pipelines)(uint64_t device, uint64_t pipeline_cache,
	uint32_t create_info_count, uint64_t p_create_infos, uint64_t p_allocator, uint64_t p_pipelines);
int32_t CTIL_N(host_vk_create_sampler)(uint64_t device, uint64_t p_create_info, uint64_t p_allocator,
	uint64_t p_sampler);
void CTIL_N(host_vk_destroy_sampler)(uint64_t device, uint64_t sampler, uint64_t p_allocator);
int32_t CTIL_N(host_vk_create_image_view)(uint64_t device, uint64_t p_create_info, uint64_t p_allocator,
	uint64_t p_view);
void CTIL_N(host_vk_destroy_image_view)(uint64_t device, uint64_t image_view, uint64_t p_allocator);
void CTIL_N(host_vk_cmd_push_descriptor_set)(uint64_t command_buffer, uint32_t pipeline_bind_point,
	uint64_t layout, uint32_t set, uint32_t descriptor_write_count, uint64_t p_descriptor_writes);
int32_t CTIL_N(host_vk_allocate_descriptor_sets)(uint64_t device, uint64_t p_allocate_info,
	uint64_t p_descriptor_sets);
void CTIL_N(host_vk_update_descriptor_sets)(uint64_t device, uint32_t descriptor_write_count,
	uint64_t p_descriptor_writes, uint32_t descriptor_copy_count, uint64_t p_descriptor_copies);
void CTIL_N(host_vk_cmd_bind_descriptor_sets)(uint64_t command_buffer, uint32_t pipeline_bind_point,
	uint64_t layout, uint32_t first_set, uint32_t descriptor_set_count, uint64_t p_descriptor_sets,
	uint32_t dynamic_offset_count, uint64_t p_dynamic_offsets);
uint32_t CTIL_N(host_vk_on)(uint32_t key);
/* a dynamic build's questions (XSPE_VK_LIMITS=dynamic; present.c, cmake/vkdynamic.cmake): feature or limit INDEX of
   src/isa/vk/gen/limits.lisp on the run's device; defined only in a dynamic build, which alone calls them */
uint32_t CTIL_N(host_vk_feature)(uint32_t index);
uint64_t CTIL_N(host_vk_limit_u64)(uint32_t index, uint32_t element);
uint32_t CTIL_N(host_vk_limit_f32)(uint32_t index, uint32_t element);

/* the device layer (present.c, src/present/hosts.lisp) */
int32_t CTIL_N(host_vkp_open)(uint32_t width, uint32_t height, uint32_t mode);
void CTIL_N(host_vkp_close)(void);
uint64_t CTIL_N(host_vkp_device)(void);
uint64_t CTIL_N(host_vkp_pipeline_layout)(void);
uint64_t CTIL_N(host_vkp_texture_pool)(void);
uint64_t CTIL_N(host_vkp_texture_set_layout)(void);
int32_t CTIL_N(host_vkp_poll)(void);
void CTIL_N(host_vkp_title)(uint32_t c);
void CTIL_N(host_vkp_title_fact)(uint32_t which);
void CTIL_N(host_vkp_video_mode)(uint32_t width, uint32_t height);
uint32_t CTIL_N(host_vkp_surface_size)(void);
void CTIL_N(host_vkp_show_rect)(uint32_t x, uint32_t y, uint32_t w, uint32_t h);
uint32_t CTIL_N(host_vkp_image)(uint32_t width, uint32_t height, uint32_t format);
uint32_t CTIL_N(host_vkp_image_layers)(uint32_t width, uint32_t height, uint32_t format, uint32_t layers);
uint64_t CTIL_N(host_vkp_image_view)(uint32_t image);
uint64_t CTIL_N(host_vkp_image_layer_view)(uint32_t image, uint32_t layer);
uint64_t CTIL_N(host_vkp_upload_buffer)(uint32_t k);
uint32_t CTIL_N(host_vkp_upload_chunk)(void);
uint32_t CTIL_N(host_vkp_upload_cached)(void);
uint32_t CTIL_N(host_vkp_vram_visible)(void);
uint32_t CTIL_N(host_vkp_host_image_copy)(void);
uint32_t CTIL_N(host_vkp_astc_ldr)(void);
uint32_t CTIL_N(host_vkp_host_mem_import_align)(void);
uint64_t CTIL_N(host_vkp_import_host_buffer)(uint64_t ptr, uint64_t size);
void CTIL_N(host_vkp_free_imported_buffer)(uint64_t handle);
uint32_t CTIL_N(host_vkp_present_direct)(void);
void CTIL_N(host_vkp_set_present_direct)(uint32_t on);
uint32_t CTIL_N(host_vkp_frame_dump)(void);
void CTIL_N(host_vkp_set_frame_dump)(uint32_t on);
uint32_t CTIL_N(host_vkp_sync_writeback)(void);
uint64_t CTIL_N(host_vkp_now_ns)(void);
void CTIL_N(host_vkp_read_barrier)(uint64_t command_buffer);
uint32_t CTIL_N(host_vkp_upload_size)(void);
uint32_t CTIL_N(host_vkp_in_flight)(void);
uint32_t CTIL_N(host_vkp_format_features)(uint32_t format);
void CTIL_N(host_vkp_say_depth_formats)(void);
uint32_t CTIL_N(host_vkp_key_off)(const char *key);
void CTIL_N(host_vkp_say)(const char *s);
void CTIL_N(host_vkp_put8)(uint32_t offset, uint32_t value);
void CTIL_N(host_vkp_put16)(uint32_t offset, uint32_t value);
void CTIL_N(host_vkp_put32)(uint32_t offset, uint32_t value);
void CTIL_N(host_vkp_put64)(uint32_t offset, uint64_t value);
uint64_t CTIL_N(host_vkp_up_get64)(uint32_t offset);
void CTIL_N(host_vkp_put_words)(uint32_t offset, const uint32_t *words, uint32_t from, uint32_t count);
void CTIL_N(host_vkp_put_span)(uint32_t offset, const uint32_t *words, uint32_t from, uint32_t count);
void CTIL_N(host_vkp_put_pages)(uint32_t offset, const uint32_t *words, uint32_t from, uint32_t count);
void CTIL_N(host_vkp_put_span64)(uint32_t offset, const uint64_t *words, uint32_t from, uint32_t count);
uint64_t CTIL_N(host_vkp_frame_begin)(void);
void CTIL_N(host_vkp_pass_barrier)(void);
void CTIL_N(host_vkp_pass_barrier_domains)(uint32_t domains);
void CTIL_N(host_vkp_bind_programs)(uint32_t vp_offset, uint32_t fp_offset);
void CTIL_N(host_vkp_bind_gcn)(uint32_t offset);
void CTIL_N(host_vkp_bind_vertex_buffer)(uint64_t command_buffer, uint32_t binding, uint64_t buffer,
	uint64_t offset, uint64_t size);
uint32_t CTIL_N(host_vkp_shade_debug)(void);
int32_t CTIL_N(host_vkp_frame_end)(uint32_t image);
uint32_t CTIL_N(host_vkp_pixel)(uint32_t x, uint32_t y);
int32_t CTIL_N(host_vkp_dump)(const char *path);
uint32_t CTIL_N(host_vkp_texture)(uint32_t width, uint32_t height, uint32_t depth, uint32_t layers,
	uint32_t levels, uint32_t format, uint32_t flags);
void CTIL_N(host_vkp_image_free)(uint32_t image);
uint64_t CTIL_N(host_vkp_image_handle)(uint32_t image);
uint32_t CTIL_N(host_vkp_image_gen)(uint32_t image);
void CTIL_N(host_vkp_image_use)(uint32_t image, uint32_t use);
void CTIL_N(host_vkp_texture_copy)(uint32_t image, uint32_t level, uint32_t layer, uint32_t width,
	uint32_t height, uint32_t depth, uint32_t offset);
void CTIL_N(host_vkp_texture_copy_aspect)(uint32_t image, uint32_t level, uint32_t layer, uint32_t width,
	uint32_t height, uint32_t depth, uint32_t offset, uint32_t aspect);
void CTIL_N(host_vkp_texture_copy_box)(uint32_t image, uint32_t level, uint32_t layer, uint32_t x, uint32_t y,
	uint32_t z, uint32_t width, uint32_t height, uint32_t depth, uint32_t offset, uint32_t aspect);
void CTIL_N(host_vkp_tex_cpu_begin)(uint32_t offset, uint32_t bytes);
void CTIL_N(host_vkp_tex_cpu_end)(void);
void CTIL_N(host_vkp_put_guest)(uint32_t offset, uint32_t ea, uint32_t bytes, uint32_t swap);
void CTIL_N(host_vkp_put_wmem)(uint32_t offset, uint64_t ea, uint32_t bytes);
void CTIL_N(host_vkp_zero)(uint32_t offset, uint32_t bytes);
void CTIL_N(host_vkp_put_constants)(uint32_t offset, const uint32_t *words, uint32_t bytes);
uint32_t CTIL_N(host_vkp_put_indices)(uint32_t offset, uint32_t ea, uint32_t count, uint32_t wide, uint32_t restart,
	uint32_t restart_index);
int32_t CTIL_N(host_vkp_put_quad_indices)(uint32_t offset, uint32_t quad_count, uint32_t first);
void CTIL_N(host_vkp_put_guest_strided)(uint32_t offset, uint32_t ea, uint32_t count, uint32_t stride, uint32_t bytes,
	uint32_t step, uint32_t swap);
uint32_t CTIL_N(host_vkp_image_blit)(uint32_t src, uint32_t dst, uint32_t level, uint32_t layer, uint32_t width,
	uint32_t height);
int32_t CTIL_N(host_vkp_read_image)(uint32_t image, uint32_t width, uint32_t height, uint32_t offset,
	uint32_t texel_bytes);
int32_t CTIL_N(host_vkp_read_image_aspect)(uint32_t image, uint32_t width, uint32_t height, uint32_t offset,
	uint32_t texel_bytes, uint32_t aspect);
int32_t CTIL_N(host_vkp_read_image_rect)(uint32_t image, uint32_t x, uint32_t y, uint32_t width, uint32_t height,
	uint32_t offset, uint32_t texel_bytes, uint32_t aspect);
void CTIL_N(host_vkp_wait)(void);
void CTIL_N(host_vkp_wait_last)(void);
void CTIL_N(host_vkp_get_guest)(uint32_t ea, uint32_t offset, uint32_t bytes, uint32_t swap);
void CTIL_N(host_vkp_get_guest_rect)(uint32_t ea, uint32_t offset, uint32_t row_bytes, uint32_t height,
	uint32_t dst_pitch, uint32_t swap);
int32_t CTIL_N(host_vkp_defer_writeback)(uint32_t image, uint32_t width, uint32_t height, uint32_t texel_bytes,
	uint32_t ea, uint32_t dst_pitch, uint32_t swap);
uint32_t CTIL_N(host_vkp_get)(uint32_t offset, uint32_t bytes);
void CTIL_N(host_vkp_get_span)(uint32_t offset, uint32_t *words, uint32_t from, uint32_t count);
uint64_t CTIL_N(host_vkp_hash_rgb)(uint32_t offset, uint32_t pixels);
int32_t CTIL_N(host_vkp_hash_later)(uint32_t image, uint32_t width, uint32_t height);
uint32_t CTIL_N(host_vkp_hashes)(void);
uint64_t CTIL_N(host_vkp_hash_take)(void);
void CTIL_N(host_vkp_flush)(void);
/* occlusion queries (SAMPLES_PASSED) */
uint32_t CTIL_N(host_vkp_query_begin)(void);
void CTIL_N(host_vkp_query_end)(void);
uint32_t CTIL_N(host_vkp_query_room)(void);
void CTIL_N(host_vkp_query_clear)(void);
uint64_t CTIL_N(host_vkp_query_read)(void);
/* the rasterizers' memory (src/present/raster.lisp) */
int32_t CTIL_N(host_vkp_raster_open)(uint32_t width, uint32_t height, uint32_t bits);
int32_t CTIL_N(host_vkp_recs_open)(uint32_t size, uint32_t kind);
void CTIL_N(host_vkp_recs_put32)(uint32_t offset, uint32_t value);
void CTIL_N(host_vkp_recs_put_span)(uint32_t offset, const uint32_t *words, uint32_t from, uint32_t count);
uint32_t CTIL_N(host_vkp_shader_int64)(void);
uint32_t CTIL_N(host_vkp_shader_float64)(void);
uint32_t CTIL_N(host_vkp_raster_data_range)(void);
uint64_t CTIL_N(host_vkp_raster_pipeline)(uint64_t module);
void CTIL_N(host_vkp_raster_barrier)(uint32_t kind, uint32_t src_stage, uint32_t dst_stage);
void CTIL_N(host_vkp_raster_dispatch)(uint64_t pipeline, uint32_t offset, uint32_t gx, uint32_t gy);
void CTIL_N(host_vkp_raster_dispatch_recs)(uint64_t pipeline, uint32_t offset, uint32_t gx, uint32_t gy);
void CTIL_N(host_vkp_raster_upload)(uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t offset);
int32_t CTIL_N(host_vkp_raster_read)(uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t offset);
int32_t CTIL_N(host_vkp_raster_read_runs)(const uint32_t *starts, const uint32_t *counts, uint32_t nruns);
uint32_t CTIL_N(host_vkp_raster_output)(uint32_t w, uint32_t h);
/* GCN compute programs (src/isel/pm4vkwg.lisp) */
uint64_t CTIL_N(host_vkp_compute_pipeline)(uint64_t module);
void CTIL_N(host_vkp_compute_dispatch)(uint64_t pipeline, uint32_t offset, uint32_t n, uint64_t writes,
	uint32_t gx, uint32_t gy, uint32_t gz);
void CTIL_N(host_vkp_upload_to_guest)(uint32_t ea, uint32_t offset, uint32_t bytes);
void CTIL_N(vk_cmd_state_reset)(uint64_t command_buffer);

#endif
