-- User-tunable thresholds. Units are metres, seconds and km/h.
return {
    update_seconds = 0.5,
    traffic_radius_metres = 300,
    player_ahead_reach_metres = 100,
    max_recent_events = 6,
    strategy_min_confidence = 0.30,

    intersection = {
        enabled = true,
        horizon_seconds = 4.0,
        minimum_conflict_time_seconds = 0.35,
        minimum_crossing_angle_degrees = 30,
        maximum_crossing_angle_degrees = 150,
        minimum_vehicle_speed_mps = 0.7,
        clearance_metres = 1.0,
        vehicle_class_clearance_metres = {
            car = 0.0, taxi = 0.0, bicycle = 0.0,
            bus = 0.65, timetable_bus = 0.75,
            truck = 0.85, tram = 0.80
        },
        maximum_vertical_separation_metres = 3.5,
        occupied_radius_metres = 3.5,
        arrival_priority_margin_seconds = 0.65,
        stop_threshold_seconds = 1.35,
        brake_threshold_seconds = 2.8,
        min_confidence = 0.60,
        courtesy_wait_seconds = 8.0,
        courtesy_stopped_speed_mps = 0.35,
        courtesy_wait_advantage_seconds = 4.0
    },

    intersection_stability = {
        enabled = true,
        hold_seconds = 1.5
    },

    maneuver_awareness = {
        enabled = true,
        minimum_sample_interval_seconds = 0.2,
        maximum_sample_interval_seconds = 1.5,
        acceleration_threshold_mps2 = 0.45,
        turn_rate_threshold_degrees_per_second = 7
    },

    adaptive_driver_behaviour = {
        enabled = true,
        minimum_confidence = 0.75
    },

    following_calibration = {
        enabled = true,
        minimum_speed_kmh = 10,
        maximum_speed_difference_kmh = 5,
        minimum_gap_metres = 5,
        maximum_gap_metres = 60,
        target_following_time_seconds = 1.8,
        ema_alpha = 0.10,
        minimum_samples_for_confidence = 40
    },

    queue_wave_awareness = {
        enabled = true,
        minimum_sample_interval_seconds = 0.2,
        maximum_sample_interval_seconds = 1.5,
        ema_alpha = 0.35,
        queue_wave_deceleration_threshold_mps2 = 0.45
    },

    adaptive_calibration = {
        enabled = true,
        minimum_sample_interval_seconds = 0.2,
        maximum_sample_interval_seconds = 1.5,
        minimum_speed_kmh = 5,
        minimum_braking_deceleration_mps2 = 0.35,
        maximum_braking_deceleration_mps2 = 6.0,
        ema_alpha = 0.12,
        reference_braking_deceleration_mps2 = 2.5,
        recommendation_scale_mps2 = 3.0,
        minimum_samples_for_confidence = 30
    },

    circulating_motion_awareness = {
        enabled = true,
        max_sample_gap_seconds = 1.5,
        minimum_speed_kmh = 5,
        minimum_turn_rate_degrees_per_second = 8,
        maximum_turn_rate_degrees_per_second = 70,
        minimum_radius_metres = 5,
        maximum_radius_metres = 35,
        minimum_turn_duration_seconds = 1.0,
        minimum_sample_displacement_metres = 0.25
    },

    traffic_flow = {
        enabled = true,
        lookahead_metres = 45,
        max_lateral_metres = 3.2,
        max_heading_difference_degrees = 25,
        queue_speed_kmh = 8,
        minimum_queue_vehicles = 2,
        approach_speed_kmh = 12,
        slow_target_speed_kmh = 12,
        queue_link_gap_metres = 16
    },

    stopped_vehicle_awareness = {
        enabled = true,
        lookahead_metres = 65,
        minimum_ahead_metres = 7,
        max_lateral_metres = 3.0,
        max_heading_difference_degrees = 22,
        max_vertical_separation_metres = 3.5,
        stopped_speed_kmh = 1.0,
        minimum_standing_seconds = 3.0,
        approach_speed_kmh = 8.0,
        brake_early_distance_metres = 28,
        stop_distance_metres = 9
    },

    cut_in_awareness = {
        enabled = true,
        corridor_margin_metres = 0.35,
        max_lateral_metres = 7.0,
        minimum_lateral_closing_mps = 0.35,
        max_time_to_corridor_seconds = 2.5,
        lookahead_metres = 45,
        minimum_ahead_metres = 4,
        minimum_ego_speed_kmh = 8,
        max_heading_difference_degrees = 45,
        max_vertical_separation_metres = 3.5,
        max_sample_gap_seconds = 1.5
    },

    pedestrian_awareness = {
        enabled = true,
        radius_metres = 35,
        forward_corridor_metres = 3.5,
        lookahead_metres = 25,
        minimum_speed_kmh = 5,
        critical_distance_metres = 5,
        warning_distance_metres = 12
    },

    traffic_context = {
        stopped_speed_kmh = 2.0,
        creep_speed_kmh = 8.0,
        moving_speed_kmh = 8.0,
        queue_closing_speed_kmh = 3.0
    },
    risk = {
        critical_gap_metres = 0.5,
        close_gap_metres = 1.5,
        moving_speed_kmh = 8.0,
        closing_speed_kmh = 3.0,
        critical_headway_seconds = 0.5,
        critical_ttc_seconds = 2.0,
        warning_gap_metres = 3.0,
        warning_headway_seconds = 1.0,
        warning_ttc_seconds = 4.0,
        stationary_lead_speed_kmh = 1.5,
        stationary_min_speed_mps = 5.0,
        stationary_gap_speed_factor = 0.7,
        -- Backward-compatible thresholds for player_perception.lua, whose API distance is not a bumper gap.
        critical_distance_metres = 1.5,
        warning_distance_metres = 3.0,
        stationary_min_player_speed_mps = 5.0,
        braking_range_min_metres = 12.0,
        braking_range_speed_factor = 1.5
    },

    following = {
        safe_gap_base_metres = 4.0,
        safe_gap_headway_seconds = 1.6,
        target_distance_gain = 0.6,
        target_rise_rate_kmh_per_second = 2.5,
        target_fall_rate_kmh_per_second = 4.0,
        urgent_advisory_ttc_seconds = 2.5
    },

    controller_guard = {
        maximum_throttle = 0.35,
        maximum_brake = 0.65,
        mutual_exclusion_epsilon = 0.001,
        hard_stop_target_tolerance_kmh = 0.05
    },

    controller = {
        enabled_by_default = false,
        allow_experimental_control = false, -- keep actuator writes locked until Golf 2 variables are validated
        update_seconds = 0.2,
        max_speed_kmh = 20,
        overspeed_handback_margin_kmh = 1.5,
        lead_hold_seconds = 0.4,
        cruise_fraction = 0.75,
        safe_gap_base_metres = 4.0,
        following_headway_seconds = 1.8,
        distance_gain = 0.6,
        deadband_kmh = 0.5,
        throttle_gain = 0.025,
        brake_gain = 0.04,
        max_throttle = 0.20,
        max_brake = 0.25,
        telemetry_interval_seconds = 1.0,
        telemetry_max_samples = 30,
        max_observation_age_seconds = 1.0,
        max_speed_without_lead_kmh = 15,
        emergency_gap_metres = 2.5
    },

    telemetry = {
        sample_interval_seconds = 0.5,
        log_interval_seconds = 1.0,
        max_samples = 240
    },

    player_telemetry = {
        max_samples = 240,
        log_interval_seconds = 1.0,
        max_sample_gap_seconds = 2.0,
        braking_threshold_kmh_s = -0.5
    },

    prediction = {
        horizon_seconds = 3.0,
        projection_step_seconds = 0.5,
        acceleration_filter_alpha = 0.45,
        max_acceleration_kmh_s = 8.0,
        max_deceleration_kmh_s = 12.0,
        max_sample_gap_seconds = 2.0,
        track_timeout_seconds = 8.0,
        critical_gap_metres = 1.5,
        warning_gap_metres = 3.0,
        safe_gap_base_metres = 4.0,
        safe_gap_headway_seconds = 1.6,
        target_distance_gain = 0.6
    },

    stability = {
        risk_clear_delay_seconds = 1.5
    }
}
