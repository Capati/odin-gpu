export const EXAMPLE_CATEGORIES = [
  "Basics",
  "Rendering",
  "Compute",
  "Advanced",
  "RT",
  "UI",
  "Assets",
] as const;

export type ExampleCategory = (typeof EXAMPLE_CATEGORIES)[number];

const CATEGORY_BY_NAME: Record<string, ExampleCategory> = {
  minimal: "Basics",
  clear_screen: "Basics",
  triangle: "Basics",
  square: "Basics",
  blend: "Basics",
  vertex_buffer: "Basics",
  immediates: "Basics",
  coordinate_system: "Basics",

  cube: "Rendering",
  rotating_cube: "Rendering",
  two_cubes: "Rendering",
  instanced_cube: "Rendering",
  textured_cube: "Rendering",
  fractal_cube: "Rendering",
  cubemap: "Rendering",
  cubemap_array: "Rendering",
  texture_3d: "Rendering",
  points: "Rendering",
  out_of_bounds_viewport: "Rendering",
  stencil_triangles: "Rendering",
  pristine_grid: "Rendering",
  msaa: "Rendering",
  msaa_alpha_to_coverage: "Rendering",
  shadow_mapping: "Rendering",
  hdr_bloom: "Rendering",
  specialization_constants: "Rendering",
  vertex_attributes: "Rendering",
  texture_mapping: "Rendering",
  texture_array: "Rendering",
  texture_binding_arrays: "Rendering",
  mipmap_generation: "Rendering",
  spherical_env_mapping: "Rendering",
  screenshot: "Rendering",
  pbr_basic: "Rendering",
  gears: "Rendering",
  text_overlay: "Rendering",
  offscreen: "Rendering",
  radial_blur: "Rendering",
  particle_system: "Rendering",
  deferred: "Rendering",

  compute_shader: "Compute",
  game_of_life: "Compute",
  prng: "Compute",

  timestamp_query: "Advanced",
  occlusion_query: "Advanced",
  render_bundles: "Advanced",

  mesh_shader: "RT",
  ray_traced_triangle: "RT",

  microui: "UI",
  imgui: "UI",

  gltf_cube: "Assets",
  obj_model: "Assets",
  gltf_viewer: "Assets",
};

export function getExampleCategory(name: string): ExampleCategory {
  return CATEGORY_BY_NAME[name] ?? "Rendering";
}
