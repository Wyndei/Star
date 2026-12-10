// godot LayerProcGen implementation
// original by RuneVision https://runevision.github.io/LayerProcGen/index.html

#pragma once

#include <map>

#include <godot_cpp/variant/vector2i.hpp>

template <typename L>
class ChunkLayer;
template <typename L>
class LayerChunk;


template <typename L> // layer class
class ChunkLayer{

    private:

    std::map<Vector2i, LayerChunk<L>> chunks;

    protected:

    public:

    bool has_chunk();
    LayerChunk<L>& generate_chunk(Vector2i chunk_coord);
    LayerChunk<L>& get_chunk(Vector2i chunk_coord);
};

template <typename L> // layer class
class LayerChunk{
    private:

    int level;
    L type;
    Vector2i chunk_pos = Vector2i(0,0);

    protected:

    public:

    virtual void Create(int level, bool destroy){};
};

