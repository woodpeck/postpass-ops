local srid = 4326
local multi_geometry = true

-- ---------------------------------------------------------------------------

-- Objects with any of the following keys will be treated as polygon
local polygon_keys = {
    'abandoned:aeroway',
    'abandoned:amenity',
    'abandoned:building',
    'abandoned:landuse',
    'abandoned:power',
    'aeroway',
    'allotments',
    'amenity',
    'area:highway',
    'craft',
    'building',
    'building:part',
    'club',
    'golf',
    'emergency',
    'harbour',
    'healthcare',
    'historic',
    'landuse',
    'leisure',
    'man_made',
    'military',
    'natural',
    'office',
    'place',
    'power',
    'public_transport',
    'shop',
    'tourism',
    'water',
    'wetland',
}

-- Objects with any of the following key/value combinations will be treated as linestring
local linestring_values = {
    golf      = { cartpath = true, hole = true, path = true },
    emergency = { designated = true, destination = true, no = true,
                  official = true, yes = true },
    historic  = { citywalls = true },
    leisure   = { track = true, slipway = true },
    man_made  = { breakwater = true, cutline = true, embankment = true,
                  groyne = true, pipeline = true },
    natural   = { cliff = true, earth_bank = true, tree_row = true,
                  ridge = true, arete = true },
    power     = { cable = true, line = true, minor_line = true },
    tourism   = { yes = true },
}

-- Objects with any of the following key/value combinations will be treated as polygon
local polygon_values = {
    aerialway = { station = true },
    boundary  = { aboriginal_lands = true, national_park = true,
                  protected_area = true },
    highway   = { services = true, rest_area = true },
    junction  = { yes = true },
    railway   = { station = true },
    waterway  = { boatyard = true, dam = true, dock = true, fuel = true,
                  riverbank = true },
}

local polygon_index = {}
for _, k in ipairs(polygon_keys) do
    polygon_index[k] = true
end


local function is_polygon(tags)
    local area_tag = tags.area
    if area_tag then
        return area_tag == 'yes'
    end

    for key, value in pairs(tags) do
        if value ~= 'no' then
            if polygon_index[key] then
                local lv = linestring_values[key]
                if not (lv and lv[value]) then
                    return true
                end
            end

            local pv = polygon_values[key]
            if pv and pv[value] then
                return true
            end
        end
    end

    return false
end


local tables = {}

tables.point = osm2pgsql.define_table{
    name = 'postpass_point',
    ids = { type = 'any', id_column = 'osm_id', type_column = 'osm_type' },
    columns = {
        { column = 'tags',  type = 'jsonb' },
        { column = 'geom',  type = 'point', projection = srid }
    },
    indexes = {
	    { column = { "geom" }, name = "postpass_point_geom_idx", method = "gist" },
	    { column = { "osm_type", "osm_id" }, name = "postpass_point_osm_type_osm_id_idx", method = "btree" },
	    { column = { "tags" }, name = "postpass_point_tags", method = "gin" },
	    { expression = "((tags->>'name'::text))" , name = "postpass_point_name", method = "btree" },
    }

}

tables.line = osm2pgsql.define_table{
    name = 'postpass_line',
    ids = { type = 'any', id_column = 'osm_id', type_column = 'osm_type' },
    columns = {
        { column = 'tags',  type = 'jsonb' },
        { column = 'geom',  type = 'multilinestring', projection = srid },
        { column = "length_m", sql_type = "double precision" }
    },
    indexes = {
	    { column = { "geom" }, name = "postpass_line_geom_idx", method = "gist" },
	    { column = { "osm_type", "osm_id" }, name = "postpass_line_osm_type_osm_id_idx", method = "btree" },
	    { column = { "tags" }, name = "postpass_line_tags", method = "gin" },
	    { expression = "((tags->>'name'::text))" , name = "postpass_line_name", method = "btree" },
	    { column = { "length_m" }, name = "postpass_line_length_m", method = "btree" },
	}
}

tables.polygon = osm2pgsql.define_table{
    name = 'postpass_polygon',
    ids = { type = 'any', id_column = 'osm_id', type_column = 'osm_type' },
    columns = {
        { column = 'tags',  type = 'jsonb' },
        { column = 'geom',  type = 'multipolygon', projection = srid },
        { column = "area_m2", sql_type = "double precision" }
    },
    indexes = {
	    { column = { "geom" }, name = "postpass_polygon_geom_idx", method = "gist" },
	    { column = { "osm_type", "osm_id" }, name = "postpass_polygon_osm_type_osm_id_idx", method = "btree" },
	    { column = { "tags" }, name = "postpass_polygon_tags", method = "gin" },

	    { expression = "((tags->>'name'::text))" , name = "postpass_polygon_name", method = "btree" },
	    { column = {"geom"}, where = "((tags->>'boundary'::text) = 'administrative'::text)" , name = "postpass_polygon_admin", method = "gist" },
	    { column = { "area_m2" }, name = "postpass_polygon_area_m2", method = "btree" },
	}
}

local function as_bool(value)
    return value == 'yes' or value == 'true' or value == '1'
end

function osm2pgsql.process_node(object)
    tables.point:insert({
        tags = object.tags,
        geom = object:as_point()
    })
end

function osm2pgsql.process_way(object)

    local polygon = is_polygon(object.tags)

    if add_area then
        polygon = true
    end

    if polygon and object.is_closed then
        tables.polygon:insert({
            tags = object.tags,
            geom = object:as_polygon(),
            area_m2 = object:as_polygon():spherical_area()
        })
    else
        tables.line:insert({
            tags = object.tags,
            geom = object:as_linestring(),
            length_m = object:as_linestring():spherical_length()
        })
    end
end

function osm2pgsql.process_relation(object)

    local rtype = object:grab_tag('type')
    if (rtype ~= 'route') and (rtype ~= 'multipolygon') and (rtype ~= 'boundary') then
        return
    end

    local make_boundary = false
    local make_polygon = false
    if rtype == 'boundary' then
        make_boundary = true
    elseif rtype == 'multipolygon' and object.tags.boundary then
        make_boundary = true
    elseif rtype == 'multipolygon' then
        make_polygon = true
    end

    if not make_polygon then
        tables.line:insert({
            tags = object.tags,
            geom = object:as_multilinestring(),
            length_m = object:as_multilinestring():spherical_length()
        })
    end

    if make_boundary or make_polygon then
        local geom = object:as_multipolygon()

        if multi_geometry then
            tables.polygon:insert({
                tags = object.tags,
                geom = geom,
                area_m2 = geom:spherical_area()
            })
        else
            for sgeom in geom:geometries() do
                tables.polygon:insert({
                    tags = object.tags,
                    geom = sgeom,
                    area_m2 = sgeom:spherical_area()
                })
            end
        end
    end
end

