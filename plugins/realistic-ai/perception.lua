-- Perception layer for OMSI Realistic AI.
-- Uses only fields documented by openOMSI's omsi.traffic.list() API.

local M = {}

local function number_or(value, fallback)
    local n = tonumber(value)
    if not n or n ~= n or n == math.huge or n == -math.huge then
        return fallback
    end
    return n
end

local function fallback_length(kind)
    -- Conservative class-specific estimates used only when the API omits a
    -- bounding-box length. A 12 m fallback for every class caused false
    -- zero-gap readings for ordinary cars.
    local lengths = {
        car = 4.5, taxi = 4.5, bicycle = 1.8,
        bus = 12.0, timetable_bus = 12.0,
        truck = 10.0, tram = 25.0
    }
    return lengths[kind] or 5.0
end

local function dimensions(vehicle)
    local box = vehicle.bounding_box or {}
    return {
        width = math.max(0.5, number_or(box.width, 2.5)),
        width_offset = number_or(box.cx, 0),
        length = math.max(1.0, number_or(box.length, fallback_length(vehicle.kind))),
        length_offset = number_or(box.cy, 0)
    }
end

local function angle_difference(a, b)
    local diff = (a - b + 180) % 360 - 180
    return math.abs(diff)
end

function M.normalize(raw)
    if type(raw) ~= "table" or type(raw.id) ~= "number" then
        return nil
    end

    local v = {
        id = raw.id,
        kind = tostring(raw.kind or "unknown"),
        name = tostring(raw.name or "Unknown vehicle"),
        x = number_or(raw.x, nil),
        y = number_or(raw.y, nil),
        z = number_or(raw.z, nil),
        heading = number_or(raw.heading, nil),
        speed = math.max(0, number_or(raw.speed, 0)),
        max_speed = math.max(0, number_or(raw.max_speed, 0)),
        waiting_for = raw.waiting_for,
        standing = math.max(0, number_or(raw.standing, 0)),
        braking = raw.braking == true,
        blinker = raw.blinker,
        distance = number_or(raw.distance, nil),
        bounding_box = raw.bounding_box
    }

    local size = dimensions(v)
    v.width = size.width
    v.length = size.length
    v.width_offset = size.width_offset
    v.length_offset = size.length_offset

    -- The API position is the vehicle origin. The bounding-box centre can be
    -- offset from it along the vehicle's right/forward axes.
    if v.x ~= nil and v.y ~= nil and v.heading ~= nil then
        local radians = math.rad(v.heading)
        local right_x, right_y = math.cos(radians), -math.sin(radians)
        local forward_x, forward_y = math.sin(radians), math.cos(radians)
        v.box_x = v.x + right_x * v.width_offset + forward_x * v.length_offset
        v.box_y = v.y + right_y * v.width_offset + forward_y * v.length_offset
    end
    return v
end

-- Finds the closest vehicle ahead in approximately the same direction and
-- corridor. Coordinates are map metres; heading is degrees clockwise from north.
local function find_lead(ego, all)
    if ego.box_x == nil or ego.box_y == nil or ego.heading == nil then
        return nil
    end

    local radians = math.rad(ego.heading)
    local forward_x = math.sin(radians)
    local forward_y = math.cos(radians)
    local right_x = math.cos(radians)
    local right_y = -math.sin(radians)

    local best = nil

    for _, other in ipairs(all) do
        if other.id ~= ego.id
            and other.box_x ~= nil
            and other.box_y ~= nil
            and other.heading ~= nil
            and angle_difference(ego.heading, other.heading) <= 35 then

            local dx = other.box_x - ego.box_x
            local dy = other.box_y - ego.box_y
            local forward = dx * forward_x + dy * forward_y
            local lateral = dx * right_x + dy * right_y
            local corridor = math.max(1.6, (ego.width + other.width) * 0.5 + 0.35)

            if forward > 0 and math.abs(lateral) <= corridor then
                local raw_gap = forward - (ego.length + other.length) * 0.5
                local gap = math.max(0, raw_gap)
                if not best or raw_gap < best.raw_gap then
                    local closing_kmh = ego.speed - other.speed
                    local ttc = nil
                    if closing_kmh > 0.5 then
                        ttc = gap / (closing_kmh / 3.6)
                    end

                    best = {
                        id = other.id,
                        kind = other.kind,
                        name = other.name,
                        speed = other.speed,
                        braking = other.braking,
                        standing = other.standing,
                        gap = gap,
                        raw_gap = raw_gap,
                        center_distance = math.sqrt(dx * dx + dy * dy),
                        overlap_suspected = raw_gap < 0,
                        lateral = lateral,
                        closing_speed = closing_kmh,
                        time_headway = (ego.speed / 3.6) > 0.1
                            and gap / (ego.speed / 3.6) or nil,
                        time_to_collision = ttc
                    }
                end
            end
        end
    end

    return best
end

function M.analyze(raw_vehicles)
    local vehicles = {}
    for _, raw in ipairs(raw_vehicles or {}) do
        local normalized = M.normalize(raw)
        if normalized then
            vehicles[#vehicles + 1] = normalized
        end
    end

    local observations = {}
    for _, vehicle in ipairs(vehicles) do
        observations[#observations + 1] = {
            vehicle = vehicle,
            lead = find_lead(vehicle, vehicles)
        }
    end
    return observations
end

return M
