#!/usr/bin/env bash

# gpu_cache.sh – Clean GPU shader caches (Mesa, AMD/RADV, NVIDIA, AppImage Mesa)

clean_gpu_cache() {
    local user_home="$1"
    local UCM_CONFINEMENT_BASE="$user_home"
    export UCM_CONFINEMENT_BASE
    declare -gA MSG 2>/dev/null || true

    local gpu_msg="--- Cleaning GPU Shader Caches ---"
    if [[ -v MSG[gpu_clean] ]]; then gpu_msg="${MSG[gpu_clean]}"; fi

    echo "$gpu_msg"

    local rc=0
    batch_empty_dirs \
        "$user_home/.cache/mesa_shader_cache" \
        "$user_home/.cache/mesa_shader_cache_db" \
        "$user_home/.cache/radv_builtin_shaders" \
        "$user_home/.cache/AppImage-Cache/mesa_shader_cache" \
        "$user_home/.nv/GLCache" \
        "$user_home/.cache/nvidia" || rc=$?
    (( rc != 1 ))
}
