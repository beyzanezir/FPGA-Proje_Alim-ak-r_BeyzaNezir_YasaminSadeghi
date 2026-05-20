module safe_top #(
    parameter int DEBOUNCE_LIMIT = 500000
)(
    input  logic        CLOCK_50,
    input  logic [9:0]  SW,
    input  logic [3:0]  KEY,
    output logic [9:0]  LEDR,
    output logic [6:0]  HEX0,
    output logic [6:0]  HEX1,
    output logic [6:0]  HEX2,
    output logic [6:0]  HEX3,
    output logic [6:0]  HEX4,
    output logic [6:0]  HEX5,

    // VGA output ports for DE1-SoC monitor interface
    output logic [7:0]  VGA_R,
    output logic [7:0]  VGA_G,
    output logic [7:0]  VGA_B,
    output logic        VGA_HS,
    output logic        VGA_VS,
    output logic        VGA_BLANK_N,
    output logic        VGA_SYNC_N,
    output logic        VGA_CLK
);

    typedef enum logic [2:0] {
        IDLE        = 3'd0,
        OPEN        = 3'd1,
        WRONG       = 3'd2,
        LOCKED      = 3'd3,
        SAVED       = 3'd4,
        VERIFY_GAME = 3'd5
    } state_t;

    state_t current_state;

    logic [3:0] entered_password;
    logic [3:0] stored_password;
    logic       password_correct;

    logic admin_request;
    logic admin_mode;
    logic [1:0] admin_step;     // 0: first question, 1: second question, 2: admin granted
    logic       admin_denied;
    logic       admin_reset_hold; // prevents returning to security questions after KEY1 while SW9 is still ON
    logic       admin_request_ui;
    logic       q1_correct;
    logic       q2_correct;

    // Robot verification quiz-game signals
    logic [3:0] selected_option;   // 0..8, shown as 1..9 on VGA
    logic       option_prev_pulse; // KEY3: previous option

    logic enter_pulse;
    logic reset_pulse;
    logic set_password_pulse;

    logic [1:0] attempt_count;

    assign entered_password = SW[3:0];
    assign password_correct = (entered_password == stored_password);
    assign admin_request    = SW[9];
    assign admin_request_ui = admin_request && !admin_reset_hold;

    // Admin security answers use SW0=A, SW1=B, SW2=C, SW3=D.
    // Q1 shuffled options: A=1453, B=1974(correct), C=1071, D=1986
    // Q2 shuffled options: A=IC,   B=MW,   C=FPGA(correct), D=DSP
    assign q1_correct =  SW[1] && !SW[0] && !SW[2] && !SW[3];
    assign q2_correct =  SW[2] && !SW[0] && !SW[1] && !SW[3];

    // =====================================================
    // VGA INTERFACE SIGNALS
    // =====================================================
    logic        clk_25MHz;
    logic [9:0]  pixel_x;
    logic [9:0]  pixel_y;
    logic        video_on;
    logic [1:0]  attempts_left;

    // attempt_count stores failed attempts: 0,1,2,3
    // attempts_left is shown on VGA as remaining rights: 3,2,1,0
    assign attempts_left = (attempt_count >= 2'd3) ? 2'd0 : (2'd3 - attempt_count);

    // 50 MHz board clock -> 25 MHz pixel clock for 640x480 @ 60 Hz VGA
    always_ff @(posedge CLOCK_50) begin
        clk_25MHz <= ~clk_25MHz;
    end

    assign VGA_CLK = clk_25MHz;

    vga_sync vga_sync_inst (
        .clk_25MHz(clk_25MHz),
        .reset(~KEY[1]),
        .hsync(VGA_HS),
        .vsync(VGA_VS),
        .video_on(video_on),
        .pixel_x(pixel_x),
        .pixel_y(pixel_y)
    );

    vga_ui vga_ui_inst (
        .pixel_x(pixel_x),
        .pixel_y(pixel_y),
        .video_on(video_on),
        .status(current_state),
        .attempts_left(attempts_left),
        .admin_request(admin_request_ui),
        .admin_mode(admin_mode),
        .admin_step(admin_step),
        .admin_denied(admin_denied),
        .selected_option(selected_option),
        .vga_r(VGA_R),
        .vga_g(VGA_G),
        .vga_b(VGA_B)
    );

    assign VGA_BLANK_N = video_on;
    assign VGA_SYNC_N  = 1'b0;

    // KEY[0] = Enter
    button_onepulse #(
        .DEBOUNCE_LIMIT(DEBOUNCE_LIMIT)
    ) enter_button (
        .clk(CLOCK_50),
        .button_n(KEY[0]),
        .pulse(enter_pulse)
    );

    // KEY[1] = Reset / Unlock
    button_onepulse #(
        .DEBOUNCE_LIMIT(DEBOUNCE_LIMIT)
    ) reset_button (
        .clk(CLOCK_50),
        .button_n(KEY[1]),
        .pulse(reset_pulse)
    );

    // KEY[2] = Save new password in admin mode
    button_onepulse #(
        .DEBOUNCE_LIMIT(DEBOUNCE_LIMIT)
    ) set_password_button (
        .clk(CLOCK_50),
        .button_n(KEY[2]),
        .pulse(set_password_pulse)
    );

    // KEY[3] = Previous option in robot quiz game
    button_onepulse #(
        .DEBOUNCE_LIMIT(DEBOUNCE_LIMIT)
    ) option_prev_button (
        .clk(CLOCK_50),
        .button_n(KEY[3]),
        .pulse(option_prev_pulse)
    );

    always_ff @(posedge CLOCK_50) begin

        // =====================================================
        // ADMIN SECURITY QUESTION FLOW
        // SW9 = admin request.
        // Q1 answer: B => SW1
        // Q2 answer: C => SW2
        // KEY0 confirms selected answer.
        // =====================================================

        if (reset_pulse) begin
            // KEY1 is used as reset/exit.
            // If it is pressed while SW9 is still ON, do NOT immediately
            // go back to the admin security questions on the next clock.
            // The user must turn SW9 OFF first, then ON again to request admin mode.
            if (current_state == LOCKED && !admin_mode) begin
                current_state <= LOCKED;
            end
            else begin
                current_state <= IDLE;
                attempt_count <= 2'd0;
            end

            admin_mode       <= 1'b0;
            admin_step       <= 2'd0;
            admin_denied     <= 1'b0;
            admin_reset_hold <= admin_request;
        end

        // Clear admin reset hold only after SW9 is turned OFF.
        else if (!admin_request && admin_reset_hold) begin
            admin_reset_hold <= 1'b0;
            admin_mode       <= 1'b0;
            admin_step       <= 2'd0;
            admin_denied     <= 1'b0;
            current_state    <= IDLE;
            attempt_count    <= 2'd0;
        end

        // SW9 is ON but admin is not granted yet: ask two security questions.
        else if (admin_request && !admin_mode && !admin_reset_hold) begin
            if (enter_pulse) begin
                case (admin_step)
                    2'd0: begin
                        if (q1_correct) begin
                            admin_step   <= 2'd1;
                            admin_denied <= 1'b0;
                        end
                        else begin
                            admin_step   <= 2'd0;
                            admin_denied <= 1'b1;
                        end
                    end

                    2'd1: begin
                        if (q2_correct) begin
                            admin_step   <= 2'd2;
                            admin_mode   <= 1'b1;
                            admin_denied <= 1'b0;
                            current_state <= IDLE;
                        end
                        else begin
                            admin_step   <= 2'd1;
                            admin_denied <= 1'b1;
                        end
                    end

                    default: begin
                        admin_step <= 2'd0;
                    end
                endcase
            end
        end

        // Admin mode is granted.
        // IMPORTANT: while admin_mode is ON, normal password checking is blocked.
        // Otherwise KEY0 could accidentally send the system to OPEN.
        else if (admin_mode) begin
            // If the admin request switch is turned OFF, leave admin mode
            // and return to normal password-entry screen without requiring reset.
            if (!admin_request) begin
                admin_mode    <= 1'b0;
                admin_step    <= 2'd0;
                admin_denied  <= 1'b0;
                current_state <= IDLE;
                attempt_count <= 2'd0;
            end
            else if (set_password_pulse) begin
                stored_password <= entered_password;
                attempt_count   <= 2'd0;
                current_state   <= SAVED;
            end
            else begin
                // Stay in SAVED while admin request switch is still ON.
                // When SW9 is turned OFF, the block above sends the system to IDLE.
                if (current_state != SAVED)
                    current_state <= IDLE;
            end
        end

        // Normal user mode: password checking is allowed only when SW9 is OFF.
        // IMPORTANT FIX: the old code had an "else if (!admin_request)" block
        // before this part, so this normal password branch was never reached.
        else if (!admin_request) begin
            admin_mode   <= 1'b0;
            admin_step   <= 2'd0;
            admin_denied <= 1'b0;

            case (current_state)

                IDLE: begin
                    if (enter_pulse) begin
                        if (password_correct) begin
                            selected_option <= 4'd0;
                            current_state <= VERIFY_GAME;
                        end
                        else begin
                            if (attempt_count == 2'd2) begin
                                current_state <= LOCKED;
                                attempt_count <= 2'd3;
                            end
                            else begin
                                current_state <= WRONG;
                                attempt_count <= attempt_count + 2'd1;
                            end
                        end
                    end
                end

                OPEN: begin
                    current_state <= OPEN;
                end

                WRONG: begin
                    if (enter_pulse) begin
                        if (password_correct) begin
                            selected_option <= 4'd0;
                            current_state <= VERIFY_GAME;
                        end
                        else begin
                            if (attempt_count == 2'd2) begin
                                current_state <= LOCKED;
                                attempt_count <= 2'd3;
                            end
                            else begin
                                current_state <= WRONG;
                                attempt_count <= attempt_count + 2'd1;
                            end
                        end
                    end
                end

                VERIFY_GAME: begin
                    // KEY2 moves forward through 9 options, KEY3 moves backward.
                    // KEY0 confirms the selected answer.
                    if (set_password_pulse) begin
                        if (selected_option == 4'd8)
                            selected_option <= 4'd0;
                        else
                            selected_option <= selected_option + 4'd1;
                    end
                    else if (option_prev_pulse) begin
                        if (selected_option == 4'd0)
                            selected_option <= 4'd8;
                        else
                            selected_option <= selected_option - 4'd1;
                    end
                    else if (enter_pulse) begin
                        // Correct answer is option 5, shown as value 8.
                        // Internal index: option 5 = selected_option 4.
                        if (selected_option == 4'd4) begin
                            current_state <= OPEN;
                            attempt_count <= 2'd0;
                        end
                        else begin
                            if (attempt_count == 2'd2) begin
                                current_state <= LOCKED;
                                attempt_count <= 2'd3;
                            end
                            else begin
                                current_state <= WRONG;
                                attempt_count <= attempt_count + 2'd1;
                            end
                        end
                    end
                end

                LOCKED: begin
                    current_state <= LOCKED;
                end

                SAVED: begin
                    current_state <= SAVED;
                end

                default: begin
                    current_state <= IDLE;
                end

            endcase
        end
    end

    // LED output logic
    always_comb begin
        LEDR = 10'b0000000000;

        case (current_state)

            IDLE: begin
                LEDR[9] = enter_pulse;
            end

            OPEN: begin
                LEDR[0] = 1'b1;       // Access granted
            end

            WRONG: begin
                LEDR[1] = 1'b1;       // Wrong password
            end

            LOCKED: begin
                LEDR[2] = 1'b1;       // System locked
            end

            SAVED: begin
                LEDR[6] = 1'b1;       // New password saved
            end

            default: begin
                LEDR = 10'b0000000000;
            end

        endcase

        LEDR[3]   = admin_mode;       // Admin mode indicator
        LEDR[5:4] = attempt_count;    // Failed attempt count in binary
    end

    // Seven-segment character definitions
    // DE1-SoC HEX displays are active-low.
    localparam logic [6:0] SEG_OFF = 7'b1111111;

    localparam logic [6:0] SEG_0   = 7'b1000000;
    localparam logic [6:0] SEG_1   = 7'b1111001;
    localparam logic [6:0] SEG_2   = 7'b0100100;
    localparam logic [6:0] SEG_3   = 7'b0110000;

    localparam logic [6:0] SEG_A   = 7'b0001000;
    localparam logic [6:0] SEG_B   = 7'b0000011;
    localparam logic [6:0] SEG_C   = 7'b1000110;
    localparam logic [6:0] SEG_D   = 7'b0100001;
    localparam logic [6:0] SEG_E   = 7'b0000110;
    localparam logic [6:0] SEG_F   = 7'b0001110;
    localparam logic [6:0] SEG_I   = 7'b1111001;
    localparam logic [6:0] SEG_K   = 7'b0001001; // Approximation
    localparam logic [6:0] SEG_L   = 7'b1000111;
    localparam logic [6:0] SEG_N   = 7'b0101011; // Approximation
    localparam logic [6:0] SEG_O   = 7'b1000000;
    localparam logic [6:0] SEG_P   = 7'b0001100;
    localparam logic [6:0] SEG_R   = 7'b0101111; // Approximation
    localparam logic [6:0] SEG_S   = 7'b0010010;
    localparam logic [6:0] SEG_T   = 7'b0000111; // Approximation
    localparam logic [6:0] SEG_V   = 7'b1000001; // U/V-like

    // Convert attempt_count to seven-segment digit
    function automatic logic [6:0] attempt_to_seg(input logic [1:0] value);
        begin
            case (value)
                2'd0: attempt_to_seg = SEG_0;
                2'd1: attempt_to_seg = SEG_1;
                2'd2: attempt_to_seg = SEG_2;
                2'd3: attempt_to_seg = SEG_3;
                default: attempt_to_seg = SEG_OFF;
            endcase
        end
    endfunction

    // Display output logic
    always_comb begin

        // Default: all displays off
        HEX0 = SEG_OFF;
        HEX1 = SEG_OFF;
        HEX2 = SEG_OFF;
        HEX3 = SEG_OFF;
        HEX4 = SEG_OFF;
        HEX5 = SEG_OFF;

        case (current_state)

            IDLE: begin
                if (admin_mode) begin
                    // Show "Ad"
                    // HEX2 HEX1 = A d
                    HEX2 = SEG_A;
                    HEX1 = SEG_D;
                end
                else begin
                    // Show "EntEr"
                    // HEX4 HEX3 HEX2 HEX1 HEX0 = E n t E r
                    HEX4 = SEG_E;
                    HEX3 = SEG_N;
                    HEX2 = SEG_T;
                    HEX1 = SEG_E;
                    HEX0 = SEG_R;
                end
            end

            OPEN: begin
                // Show "OPEN"
                // HEX3 HEX2 HEX1 HEX0 = O P E n
                HEX3 = SEG_O;
                HEX2 = SEG_P;
                HEX1 = SEG_E;
                HEX0 = SEG_N;
            end

            WRONG: begin
                // Show "FAIL" and failed attempt count
                // HEX5 HEX4 HEX3 HEX2 HEX1 HEX0 = F A I L _ count
                HEX5 = SEG_F;
                HEX4 = SEG_A;
                HEX3 = SEG_I;
                HEX2 = SEG_L;
                HEX1 = SEG_OFF;
                HEX0 = attempt_to_seg(attempt_count);
            end

            LOCKED: begin
                // Show "LOCK"
                // HEX3 HEX2 HEX1 HEX0 = L O C K
                HEX3 = SEG_L;
                HEX2 = SEG_O;
                HEX1 = SEG_C;
                HEX0 = SEG_K;
            end

            SAVED: begin
                // Show "SAVEd"
                // HEX5 HEX4 HEX3 HEX2 HEX1 = S A V E d
                HEX5 = SEG_S;
                HEX4 = SEG_A;
                HEX3 = SEG_V;
                HEX2 = SEG_E;
                HEX1 = SEG_D;
                HEX0 = SEG_OFF;
            end

            VERIFY_GAME: begin
                // Show "bot" approximately on 7-seg while VGA shows full robot check
                HEX2 = SEG_B;
                HEX1 = SEG_O;
                HEX0 = SEG_T;
            end

            default: begin
                HEX0 = SEG_OFF;
                HEX1 = SEG_OFF;
                HEX2 = SEG_OFF;
                HEX3 = SEG_OFF;
                HEX4 = SEG_OFF;
                HEX5 = SEG_OFF;
            end

        endcase
    end

    initial begin
        stored_password = 4'b1010; // default password
        attempt_count   = 2'd0;
        current_state   = IDLE;
        admin_mode      = 1'b0;
        admin_step      = 2'd0;
        admin_denied    = 1'b0;
        admin_reset_hold = 1'b0;
        selected_option = 4'd0;
        clk_25MHz       = 1'b0;
    end

endmodule


module button_onepulse #(
    parameter int DEBOUNCE_LIMIT = 500000
)(
    input  logic clk,
    input  logic button_n,
    output logic pulse
);

    logic sync_0;
    logic sync_1;
    logic pressed_raw;

    logic debounced_pressed;
    logic debounced_pressed_d;

    localparam int COUNTER_WIDTH = 20;
    logic [COUNTER_WIDTH-1:0] counter;

    assign pressed_raw = ~sync_1;

    always_ff @(posedge clk) begin
        sync_0 <= button_n;
        sync_1 <= sync_0;

        if (pressed_raw == debounced_pressed) begin
            counter <= 0;
        end
        else begin
            if (counter >= DEBOUNCE_LIMIT - 1) begin
                debounced_pressed <= pressed_raw;
                counter <= 0;
            end
            else begin
                counter <= counter + 1'b1;
            end
        end

        debounced_pressed_d <= debounced_pressed;
        pulse <= debounced_pressed & ~debounced_pressed_d;
    end

    initial begin
        sync_0              = 1'b1;
        sync_1              = 1'b1;
        debounced_pressed   = 1'b0;
        debounced_pressed_d = 1'b0;
        counter             = 0;
        pulse               = 1'b0;
    end

endmodule

// =====================================================
// VGA SYNC: 640x480 @ 60 Hz timing
// =====================================================
module vga_sync (
    input  logic       clk_25MHz,
    input  logic       reset,

    output logic       hsync,
    output logic       vsync,
    output logic       video_on,

    output logic [9:0] pixel_x,
    output logic [9:0] pixel_y
);

    localparam int H_DISPLAY = 640;
    localparam int H_FRONT   = 16;
    localparam int H_SYNC    = 96;
    localparam int H_BACK    = 48;
    localparam int H_TOTAL   = 800;

    localparam int V_DISPLAY = 480;
    localparam int V_FRONT   = 10;
    localparam int V_SYNC    = 2;
    localparam int V_BACK    = 33;
    localparam int V_TOTAL   = 525;

    logic [9:0] h_count;
    logic [9:0] v_count;

    always_ff @(posedge clk_25MHz or posedge reset) begin
        if (reset) begin
            h_count <= 10'd0;
            v_count <= 10'd0;
        end
        else begin
            if (h_count == H_TOTAL - 1) begin
                h_count <= 10'd0;

                if (v_count == V_TOTAL - 1)
                    v_count <= 10'd0;
                else
                    v_count <= v_count + 10'd1;
            end
            else begin
                h_count <= h_count + 10'd1;
            end
        end
    end

    assign pixel_x = h_count;
    assign pixel_y = v_count;

    assign video_on = (h_count < H_DISPLAY) && (v_count < V_DISPLAY);

    // VGA sync pulses are active-low
    assign hsync = ~((h_count >= H_DISPLAY + H_FRONT) &&
                     (h_count <  H_DISPLAY + H_FRONT + H_SYNC));

    assign vsync = ~((v_count >= V_DISPLAY + V_FRONT) &&
                     (v_count <  V_DISPLAY + V_FRONT + V_SYNC));

endmodule


// =====================================================
// VGA UI: Color boxes + text interface
// =====================================================
module vga_ui (
    input  logic [9:0] pixel_x,
    input  logic [9:0] pixel_y,
    input  logic       video_on,

    input  logic [2:0] status,
    input  logic [1:0] attempts_left,
    input  logic       admin_request,
    input  logic       admin_mode,
    input  logic [1:0] admin_step,
    input  logic       admin_denied,
    input  logic [3:0] selected_option,

    output logic [7:0] vga_r,
    output logic [7:0] vga_g,
    output logic [7:0] vga_b
);

    // Must match safe_top state encoding
    localparam logic [2:0] STATUS_IDLE   = 3'd0;
    localparam logic [2:0] STATUS_OPEN   = 3'd1;
    localparam logic [2:0] STATUS_WRONG  = 3'd2;
    localparam logic [2:0] STATUS_LOCKED = 3'd3;
    localparam logic [2:0] STATUS_SAVED  = 3'd4;
    localparam logic [2:0] STATUS_VERIFY = 3'd5;

    logic title_area;
    logic status_area;
    logic attempt_area;
    logic admin_area;
    logic border_area;
    logic auth_screen;
    logic verify_screen;

    assign title_area   = (pixel_x >= 80  && pixel_x < 560 && pixel_y >= 40  && pixel_y < 100);
    assign status_area  = (pixel_x >= 100 && pixel_x < 540 && pixel_y >= 150 && pixel_y < 250);
    assign attempt_area = (pixel_x >= 100 && pixel_x < 540 && pixel_y >= 280 && pixel_y < 340);
    assign admin_area   = (pixel_x >= 100 && pixel_x < 540 && pixel_y >= 370 && pixel_y < 430);

    assign border_area = ((pixel_x >= 60 && pixel_x < 580 && pixel_y >= 25 && pixel_y < 30)  ||
                          (pixel_x >= 60 && pixel_x < 580 && pixel_y >= 450 && pixel_y < 455) ||
                          (pixel_x >= 60 && pixel_x < 65  && pixel_y >= 25 && pixel_y < 455) ||
                          (pixel_x >= 575 && pixel_x < 580 && pixel_y >= 25 && pixel_y < 455));

    assign auth_screen = admin_request && !admin_mode;
    assign verify_screen = (status == STATUS_VERIFY);

    logic opt1_area, opt2_area, opt3_area;
    logic opt4_area, opt5_area, opt6_area;
    logic opt7_area, opt8_area, opt9_area;
    logic selected_area;

    assign opt1_area = (pixel_x >= 100 && pixel_x < 230 && pixel_y >= 190 && pixel_y < 230);
    assign opt2_area = (pixel_x >= 255 && pixel_x < 385 && pixel_y >= 190 && pixel_y < 230);
    assign opt3_area = (pixel_x >= 410 && pixel_x < 540 && pixel_y >= 190 && pixel_y < 230);

    assign opt4_area = (pixel_x >= 100 && pixel_x < 230 && pixel_y >= 250 && pixel_y < 290);
    assign opt5_area = (pixel_x >= 255 && pixel_x < 385 && pixel_y >= 250 && pixel_y < 290);
    assign opt6_area = (pixel_x >= 410 && pixel_x < 540 && pixel_y >= 250 && pixel_y < 290);

    assign opt7_area = (pixel_x >= 100 && pixel_x < 230 && pixel_y >= 310 && pixel_y < 350);
    assign opt8_area = (pixel_x >= 255 && pixel_x < 385 && pixel_y >= 310 && pixel_y < 350);
    assign opt9_area = (pixel_x >= 410 && pixel_x < 540 && pixel_y >= 310 && pixel_y < 350);

    assign selected_area = ((selected_option == 4'd0) && opt1_area) ||
                           ((selected_option == 4'd1) && opt2_area) ||
                           ((selected_option == 4'd2) && opt3_area) ||
                           ((selected_option == 4'd3) && opt4_area) ||
                           ((selected_option == 4'd4) && opt5_area) ||
                           ((selected_option == 4'd5) && opt6_area) ||
                           ((selected_option == 4'd6) && opt7_area) ||
                           ((selected_option == 4'd7) && opt8_area) ||
                           ((selected_option == 4'd8) && opt9_area);

    // 8x8 text grid: 80 columns x 60 rows
    logic [6:0] char_col;
    logic [5:0] char_row;
    logic [2:0] font_x;
    logic [2:0] font_y;
    logic [7:0] ascii_code;
    logic [7:0] font_line;
    logic       text_on;

    assign char_col   = pixel_x[9:3];
    assign char_row   = pixel_y[8:3];
    assign font_x     = pixel_x[2:0];
    assign font_y     = pixel_y[2:0];
    assign ascii_code = get_char(char_col, char_row, status, attempts_left, admin_request, admin_mode, admin_step, admin_denied, selected_option);
    assign font_line  = font8x8(ascii_code, font_y);
    assign text_on    = (ascii_code != 8'd32) && font_line[7 - font_x];

    always_comb begin
        vga_r = 8'd0;
        vga_g = 8'd0;
        vga_b = 8'd0;

        if (video_on) begin

            // Admin security questions: black screen + white text only.
            // This prevents the question text from mixing with the normal UI boxes.
            if (auth_screen || verify_screen) begin
                vga_r = 8'd0;
                vga_g = 8'd0;
                vga_b = 8'd0;

                if (border_area) begin
                    vga_r = 8'd255;
                    vga_g = 8'd255;
                    vga_b = 8'd255;
                end

                if (verify_screen && selected_area) begin
                    vga_r = 8'd0;
                    vga_g = 8'd150;
                    vga_b = 8'd70;
                end
            end

            else begin
                vga_r = 8'd10;
                vga_g = 8'd10;
                vga_b = 8'd30;

                if (border_area) begin
                    vga_r = 8'd255;
                    vga_g = 8'd255;
                    vga_b = 8'd255;
                end

                if (title_area) begin
                    vga_r = 8'd40;
                    vga_g = 8'd40;
                    vga_b = 8'd120;
                end

                if (status_area) begin
                case (status)
                    STATUS_IDLE: begin
                        vga_r = 8'd30;
                        vga_g = 8'd80;
                        vga_b = 8'd180;
                    end
                    STATUS_OPEN: begin
                        vga_r = 8'd0;
                        vga_g = 8'd180;
                        vga_b = 8'd60;
                    end
                    STATUS_WRONG: begin
                        vga_r = 8'd220;
                        vga_g = 8'd40;
                        vga_b = 8'd40;
                    end
                    STATUS_LOCKED: begin
                        vga_r = 8'd100;
                        vga_g = 8'd0;
                        vga_b = 8'd80;
                    end
                    STATUS_SAVED: begin
                        vga_r = 8'd220;
                        vga_g = 8'd160;
                        vga_b = 8'd0;
                    end
                    default: begin
                        vga_r = 8'd80;
                        vga_g = 8'd80;
                        vga_b = 8'd80;
                    end
                endcase
            end

            if (attempt_area) begin
                case (attempts_left)
                    2'd3: begin
                        vga_r = 8'd0;
                        vga_g = 8'd160;
                        vga_b = 8'd60;
                    end
                    2'd2: begin
                        vga_r = 8'd180;
                        vga_g = 8'd180;
                        vga_b = 8'd0;
                    end
                    2'd1: begin
                        vga_r = 8'd220;
                        vga_g = 8'd100;
                        vga_b = 8'd0;
                    end
                    default: begin
                        vga_r = 8'd220;
                        vga_g = 8'd0;
                        vga_b = 8'd0;
                    end
                endcase
            end

                if (admin_area) begin
                    if (admin_mode) begin
                        vga_r = 8'd160;
                        vga_g = 8'd0;
                        vga_b = 8'd200;
                    end
                    else begin
                        vga_r = 8'd60;
                        vga_g = 8'd60;
                        vga_b = 8'd60;
                    end
                end
            end

            // Text layer: white letters on top
            if (text_on) begin
                vga_r = 8'd255;
                vga_g = 8'd255;
                vga_b = 8'd255;
            end
        end
    end

    function automatic logic [7:0] get_char;
        input logic [6:0] col;
        input logic [5:0] row;
        input logic [2:0] st;
        input logic [1:0] att;
        input logic       admin_req;
        input logic       adm;
        input logic [1:0] adm_step;
        input logic       adm_denied;
        input logic [3:0] sel_opt;
        logic [6:0] idx;
        begin
            get_char = 8'd32; // space

            // =====================================================
            // ADMIN AUTHENTICATION SCREEN
            // SW0=A, SW1=B, SW2=C, SW3=D, KEY0=ENTER
            // =====================================================
            if (admin_req && !adm) begin

                // All admin-authentication text is intentionally kept inside
                // the white VGA border. Background is black in this mode.
                if (adm_step == 2'd0) begin
                    // Single-line question + single-line options
                    if (row == 14) get_char = msg_char(19, col, 17); // Q1 WHAT IS THE FOUNDATION YEAR OF HACETTEPE EE?
                    if (row == 22) get_char = msg_char(20, col, 23); // A 1453 B 1974 C 1071 D 1986
                end

                if (adm_step == 2'd1) begin
                    // Single-line question + single-line options
                    if (row == 14) get_char = msg_char(21, col, 22); // Q2 WHAT IS YOUR FAVORITE COURSE?
                    if (row == 22) get_char = msg_char(22, col, 26); // A IC B MW C FPGA D DSP
                end

                if (adm_denied && row == 32) get_char = msg_char(0, col, 30); // ADMIN ACCESS DENIED
                if (adm_denied && row == 34) get_char = msg_char(1, col, 35); // TRY AGAIN

                if (row == 42) get_char = msg_char(23, col, 22); // SW0 A  SW1 B  SW2 C  SW3 D
                if (row == 46) get_char = msg_char(18, col, 34); // KEY0 ENTER
            end

            // =====================================================
            // ROBOT VERIFICATION QUIZ GAME SCREEN
            // User moves between 9 options with KEY3/KEY2 and confirms with KEY0.
            // Correct answer is option 5: number 8.
            // =====================================================
            else if (st == STATUS_VERIFY) begin
                if (row == 10) get_char = msg_char(24, col, 31); // I AM NOT A ROBOT
                if (row == 16) get_char = msg_char(29, col, 28); // WHICH NUMBER IS EVEN?

                // Option texts must be range-protected.
                // Otherwise the later option on the same row overwrites the earlier ones with SPACE.
                if (row == 25) begin
                    if      (col >= 16 && col < 23) get_char = msg_char(30, col, 16); // OPT1 3
                    else if (col >= 36 && col < 43) get_char = msg_char(31, col, 36); // OPT2 7
                    else if (col >= 56 && col < 63) get_char = msg_char(32, col, 56); // OPT3 9
                end

                if (row == 32) begin
                    if      (col >= 16 && col < 23) get_char = msg_char(33, col, 16); // OPT4 5
                    else if (col >= 36 && col < 43) get_char = msg_char(34, col, 36); // OPT5 8 correct
                    else if (col >= 56 && col < 63) get_char = msg_char(35, col, 56); // OPT6 1
                end

                if (row == 39) begin
                    if      (col >= 16 && col < 24) get_char = msg_char(36, col, 16); // OPT7 11
                    else if (col >= 36 && col < 44) get_char = msg_char(37, col, 36); // OPT8 13
                    else if (col >= 56 && col < 64) get_char = msg_char(38, col, 56); // OPT9 15
                end

                if (row == 48) get_char = msg_char(39, col, 27); // SELECTED:
                if (row == 48 && col == 38) begin
                    case (sel_opt)
                        4'd0: get_char = "1";
                        4'd1: get_char = "2";
                        4'd2: get_char = "3";
                        4'd3: get_char = "4";
                        4'd4: get_char = "5";
                        4'd5: get_char = "6";
                        4'd6: get_char = "7";
                        4'd7: get_char = "8";
                        4'd8: get_char = "9";
                        default: get_char = "?";
                    endcase
                end

                if (row == 54) get_char = msg_char(40, col, 20); // KEY3 LEFT KEY2 RIGHT KEY0 ENTER
            end

            else begin

            // DIGITAL LOCK SYSTEM
            if (row == 6 && col >= 30 && col < 49) begin
                idx = col - 30;
                case (idx)
                    0:  get_char = "D";  1:  get_char = "I";  2:  get_char = "G";
                    3:  get_char = "I";  4:  get_char = "T";  5:  get_char = "A";
                    6:  get_char = "L";  7:  get_char = " ";  8:  get_char = "L";
                    9:  get_char = "O";  10: get_char = "C";  11: get_char = "K";
                    12: get_char = " ";  13: get_char = "S";  14: get_char = "Y";
                    15: get_char = "S";  16: get_char = "T";  17: get_char = "E";
                    18: get_char = "M";
                    default: get_char = " ";
                endcase
            end

            // STATUS:
            if (row == 22 && col >= 15 && col < 22) begin
                idx = col - 15;
                case (idx)
                    0: get_char = "S"; 1: get_char = "T"; 2: get_char = "A";
                    3: get_char = "T"; 4: get_char = "U"; 5: get_char = "S";
                    6: get_char = ":";
                    default: get_char = " ";
                endcase
            end

            // Dynamic status text
            if (row == 22 && col >= 24 && col < 34) begin
                idx = col - 24;
                case (st)
                    STATUS_IDLE: begin
                        case (idx)
                            0: get_char = "W"; 1: get_char = "A"; 2: get_char = "I";
                            3: get_char = "T"; 4: get_char = "I"; 5: get_char = "N";
                            6: get_char = "G";
                            default: get_char = " ";
                        endcase
                    end
                    STATUS_OPEN: begin
                        case (idx)
                            0: get_char = "O"; 1: get_char = "P"; 2: get_char = "E"; 3: get_char = "N";
                            default: get_char = " ";
                        endcase
                    end
                    STATUS_WRONG: begin
                        case (idx)
                            0: get_char = "F"; 1: get_char = "A"; 2: get_char = "I"; 3: get_char = "L";
                            default: get_char = " ";
                        endcase
                    end
                    STATUS_LOCKED: begin
                        case (idx)
                            0: get_char = "L"; 1: get_char = "O"; 2: get_char = "C";
                            3: get_char = "K"; 4: get_char = "E"; 5: get_char = "D";
                            default: get_char = " ";
                        endcase
                    end
                    STATUS_SAVED: begin
                        case (idx)
                            0: get_char = "S"; 1: get_char = "A"; 2: get_char = "V";
                            3: get_char = "E"; 4: get_char = "D";
                            default: get_char = " ";
                        endcase
                    end
                    STATUS_VERIFY: begin
                        case (idx)
                            0: get_char = "V"; 1: get_char = "E"; 2: get_char = "R";
                            3: get_char = "I"; 4: get_char = "F"; 5: get_char = "Y";
                            default: get_char = " ";
                        endcase
                    end
                    default: get_char = " ";
                endcase
            end

            // ATTEMPTS LEFT:
            if (row == 37 && col >= 15 && col < 29) begin
                idx = col - 15;
                case (idx)
                    0:  get_char = "A"; 1:  get_char = "T"; 2:  get_char = "T";
                    3:  get_char = "E"; 4:  get_char = "M"; 5:  get_char = "P";
                    6:  get_char = "T"; 7:  get_char = "S"; 8:  get_char = " ";
                    9:  get_char = "L"; 10: get_char = "E"; 11: get_char = "F";
                    12: get_char = "T"; 13: get_char = ":";
                    default: get_char = " ";
                endcase
            end

            if (row == 37 && col == 31) begin
                case (att)
                    2'd0: get_char = "0";
                    2'd1: get_char = "1";
                    2'd2: get_char = "2";
                    2'd3: get_char = "3";
                    default: get_char = "?";
                endcase
            end

            // ADMIN MODE:
            if (row == 48 && col >= 15 && col < 26) begin
                idx = col - 15;
                case (idx)
                    0:  get_char = "A"; 1:  get_char = "D"; 2:  get_char = "M";
                    3:  get_char = "I"; 4:  get_char = "N"; 5:  get_char = " ";
                    6:  get_char = "M"; 7:  get_char = "O"; 8:  get_char = "D";
                    9:  get_char = "E"; 10: get_char = ":";
                    default: get_char = " ";
                endcase
            end

            if (row == 48 && col >= 28 && col < 31) begin
                idx = col - 28;
                if (adm) begin
                    case (idx)
                        0: get_char = "O";
                        1: get_char = "N";
                        default: get_char = " ";
                    endcase
                end
                else begin
                    case (idx)
                        0: get_char = "O";
                        1: get_char = "F";
                        2: get_char = "F";
                        default: get_char = " ";
                    endcase
                end
            end
            end // normal screen else
        end
    endfunction

    // Message character helper. Text starts at start_col.
    function automatic logic [7:0] msg_char;
        input int msg_id;
        input logic [6:0] col;
        input int start_col;
        int i;
        begin
            msg_char = 8'd32;
            if (col >= start_col) begin
                i = col - start_col;
                case (msg_id)
                    // ADMIN ACCESS DENIED
                    0: case (i)
                        0:msg_char="A";1:msg_char="D";2:msg_char="M";3:msg_char="I";4:msg_char="N";5:msg_char=" ";
                        6:msg_char="A";7:msg_char="C";8:msg_char="C";9:msg_char="E";10:msg_char="S";11:msg_char="S";12:msg_char=" ";
                        13:msg_char="D";14:msg_char="E";15:msg_char="N";16:msg_char="I";17:msg_char="E";18:msg_char="D";
                        default: msg_char=" "; endcase
                    // TRY AGAIN
                    1: case (i)
                        0:msg_char="T";1:msg_char="R";2:msg_char="Y";3:msg_char=" ";4:msg_char="A";5:msg_char="G";6:msg_char="A";7:msg_char="I";8:msg_char="N";
                        default: msg_char=" "; endcase
                    // ADMIN QUESTION 1
                    2: case (i)
                        0:msg_char="A";1:msg_char="D";2:msg_char="M";3:msg_char="I";4:msg_char="N";5:msg_char=" ";
                        6:msg_char="Q";7:msg_char="U";8:msg_char="E";9:msg_char="S";10:msg_char="T";11:msg_char="I";12:msg_char="O";13:msg_char="N";14:msg_char=" ";15:msg_char="1";
                        default: msg_char=" "; endcase
                    // HACETTEPE EE
                    3: case (i)
                        0:msg_char="H";1:msg_char="A";2:msg_char="C";3:msg_char="E";4:msg_char="T";5:msg_char="T";6:msg_char="E";7:msg_char="P";8:msg_char="E";9:msg_char=" ";10:msg_char="E";11:msg_char="E";
                        default: msg_char=" "; endcase
                    // KURULUS YILI
                    4: case (i)
                        0:msg_char="K";1:msg_char="U";2:msg_char="R";3:msg_char="U";4:msg_char="L";5:msg_char="U";6:msg_char="S";7:msg_char=" ";8:msg_char="Y";9:msg_char="I";10:msg_char="L";11:msg_char="I";
                        default: msg_char=" "; endcase
                    5: case (i) 0:msg_char="A";1:msg_char=" ";2:msg_char="1";3:msg_char="4";4:msg_char="5";5:msg_char="3"; default:msg_char=" "; endcase
                    6: case (i) 0:msg_char="B";1:msg_char=" ";2:msg_char="1";3:msg_char="9";4:msg_char="7";5:msg_char="4"; default:msg_char=" "; endcase
                    7: case (i) 0:msg_char="C";1:msg_char=" ";2:msg_char="1";3:msg_char="0";4:msg_char="7";5:msg_char="1"; default:msg_char=" "; endcase
                    8: case (i) 0:msg_char="D";1:msg_char=" ";2:msg_char="1";3:msg_char="9";4:msg_char="8";5:msg_char="6"; default:msg_char=" "; endcase
                    // ADMIN QUESTION 2
                    9: case (i)
                        0:msg_char="A";1:msg_char="D";2:msg_char="M";3:msg_char="I";4:msg_char="N";5:msg_char=" ";
                        6:msg_char="Q";7:msg_char="U";8:msg_char="E";9:msg_char="S";10:msg_char="T";11:msg_char="I";12:msg_char="O";13:msg_char="N";14:msg_char=" ";15:msg_char="2";
                        default: msg_char=" "; endcase
                    10: case (i) 0:msg_char="E";1:msg_char="N";2:msg_char=" ";3:msg_char="S";4:msg_char="E";5:msg_char="V";6:msg_char="D";7:msg_char="I";8:msg_char="G";9:msg_char="I";10:msg_char="N"; default:msg_char=" "; endcase
                    11: case (i) 0:msg_char="D";1:msg_char="E";2:msg_char="R";3:msg_char="S";4:msg_char=" ";5:msg_char="N";6:msg_char="E";7:msg_char="D";8:msg_char="I";9:msg_char="R"; default:msg_char=" "; endcase
                    12: case (i) 0:msg_char="A";1:msg_char=" ";2:msg_char="I";3:msg_char="C"; default:msg_char=" "; endcase
                    13: case (i) 0:msg_char="B";1:msg_char=" ";2:msg_char="M";3:msg_char="W"; default:msg_char=" "; endcase
                    14: case (i) 0:msg_char="C";1:msg_char=" ";2:msg_char="F";3:msg_char="P";4:msg_char="G";5:msg_char="A"; default:msg_char=" "; endcase
                    15: case (i) 0:msg_char="D";1:msg_char=" ";2:msg_char="D";3:msg_char="S";4:msg_char="P"; default:msg_char=" "; endcase
                    16: case (i) 0:msg_char="S";1:msg_char="W";2:msg_char="0";3:msg_char=" ";4:msg_char="A";5:msg_char=" ";6:msg_char="S";7:msg_char="W";8:msg_char="1";9:msg_char=" ";10:msg_char="B"; default:msg_char=" "; endcase
                    17: case (i) 0:msg_char="S";1:msg_char="W";2:msg_char="2";3:msg_char=" ";4:msg_char="C";5:msg_char=" ";6:msg_char="S";7:msg_char="W";8:msg_char="3";9:msg_char=" ";10:msg_char="D"; default:msg_char=" "; endcase
                    18: case (i) 0:msg_char="K";1:msg_char="E";2:msg_char="Y";3:msg_char="0";4:msg_char=" ";5:msg_char="E";6:msg_char="N";7:msg_char="T";8:msg_char="E";9:msg_char="R"; default:msg_char=" "; endcase

                    // Q1 WHAT IS THE FOUNDATION YEAR OF HACETTEPE EE?
                    19: case (i)
                        0:msg_char="Q";1:msg_char="1";2:msg_char=" ";
                        3:msg_char="W";4:msg_char="H";5:msg_char="A";6:msg_char="T";7:msg_char=" ";
                        8:msg_char="I";9:msg_char="S";10:msg_char=" ";
                        11:msg_char="T";12:msg_char="H";13:msg_char="E";14:msg_char=" ";
                        15:msg_char="F";16:msg_char="O";17:msg_char="U";18:msg_char="N";19:msg_char="D";20:msg_char="A";21:msg_char="T";22:msg_char="I";23:msg_char="O";24:msg_char="N";25:msg_char=" ";
                        26:msg_char="Y";27:msg_char="E";28:msg_char="A";29:msg_char="R";30:msg_char=" ";
                        31:msg_char="O";32:msg_char="F";33:msg_char=" ";
                        34:msg_char="H";35:msg_char="A";36:msg_char="C";37:msg_char="E";38:msg_char="T";39:msg_char="T";40:msg_char="E";41:msg_char="P";42:msg_char="E";43:msg_char=" ";44:msg_char="E";45:msg_char="E";46:msg_char="?";
                        default: msg_char=" "; endcase
                    // A 1453 B 1974 C 1071 D 1986
                    20: case (i)
                        0:msg_char="A";1:msg_char=" ";2:msg_char="1";3:msg_char="4";4:msg_char="5";5:msg_char="3";6:msg_char=" ";7:msg_char="B";8:msg_char=" ";9:msg_char="1";10:msg_char="9";11:msg_char="7";12:msg_char="4";13:msg_char=" ";14:msg_char="C";15:msg_char=" ";16:msg_char="1";17:msg_char="0";18:msg_char="7";19:msg_char="1";20:msg_char=" ";21:msg_char="D";22:msg_char=" ";23:msg_char="1";24:msg_char="9";25:msg_char="8";26:msg_char="6";
                        default: msg_char=" "; endcase
                    // Q2 WHAT IS YOUR FAVORITE COURSE?
                    21: case (i)
                        0:msg_char="Q";1:msg_char="2";2:msg_char=" ";
                        3:msg_char="W";4:msg_char="H";5:msg_char="A";6:msg_char="T";7:msg_char=" ";
                        8:msg_char="I";9:msg_char="S";10:msg_char=" ";
                        11:msg_char="Y";12:msg_char="O";13:msg_char="U";14:msg_char="R";15:msg_char=" ";
                        16:msg_char="F";17:msg_char="A";18:msg_char="V";19:msg_char="O";20:msg_char="R";21:msg_char="I";22:msg_char="T";23:msg_char="E";24:msg_char=" ";
                        25:msg_char="C";26:msg_char="O";27:msg_char="U";28:msg_char="R";29:msg_char="S";30:msg_char="E";31:msg_char="?";
                        default: msg_char=" "; endcase
                    // A IC B MW C FPGA D DSP
                    22: case (i)
                        0:msg_char="A";1:msg_char=" ";2:msg_char="I";3:msg_char="C";4:msg_char=" ";5:msg_char="B";6:msg_char=" ";7:msg_char="M";8:msg_char="W";9:msg_char=" ";10:msg_char="C";11:msg_char=" ";12:msg_char="F";13:msg_char="P";14:msg_char="G";15:msg_char="A";16:msg_char=" ";17:msg_char="D";18:msg_char=" ";19:msg_char="D";20:msg_char="S";21:msg_char="P";
                        default: msg_char=" "; endcase
                    // SW0 A  SW1 B  SW2 C  SW3 D
                    23: case (i)
                        0:msg_char="S";1:msg_char="W";2:msg_char="0";3:msg_char=" ";4:msg_char="A";5:msg_char=" ";6:msg_char=" ";7:msg_char="S";8:msg_char="W";9:msg_char="1";10:msg_char=" ";11:msg_char="B";12:msg_char=" ";13:msg_char=" ";14:msg_char="S";15:msg_char="W";16:msg_char="2";17:msg_char=" ";18:msg_char="C";19:msg_char=" ";20:msg_char=" ";21:msg_char="S";22:msg_char="W";23:msg_char="3";24:msg_char=" ";25:msg_char="D";
                        default: msg_char=" "; endcase
                    // I AM NOT A ROBOT
                    24: case (i)
                        0:msg_char="I";1:msg_char=" ";2:msg_char="A";3:msg_char="M";4:msg_char=" ";5:msg_char="N";6:msg_char="O";7:msg_char="T";8:msg_char=" ";9:msg_char="A";10:msg_char=" ";11:msg_char="R";12:msg_char="O";13:msg_char="B";14:msg_char="O";15:msg_char="T";
                        default: msg_char=" "; endcase
                    // SELECT TARGET NUMBER
                    25: case (i)
                        0:msg_char="S";1:msg_char="E";2:msg_char="L";3:msg_char="E";4:msg_char="C";5:msg_char="T";6:msg_char=" ";7:msg_char="T";8:msg_char="A";9:msg_char="R";10:msg_char="G";11:msg_char="E";12:msg_char="T";13:msg_char=" ";14:msg_char="N";15:msg_char="U";16:msg_char="M";17:msg_char="B";18:msg_char="E";19:msg_char="R";
                        default: msg_char=" "; endcase
                    // TARGET:
                    26: case (i)
                        0:msg_char="T";1:msg_char="A";2:msg_char="R";3:msg_char="G";4:msg_char="E";5:msg_char="T";6:msg_char=":";
                        default: msg_char=" "; endcase
                    // YOUR SELECT:
                    27: case (i)
                        0:msg_char="Y";1:msg_char="O";2:msg_char="U";3:msg_char="R";4:msg_char=" ";5:msg_char="S";6:msg_char="E";7:msg_char="L";8:msg_char="E";9:msg_char="C";10:msg_char="T";11:msg_char=":";
                        default: msg_char=" "; endcase
                    // USE SW1 SW0 AND KEY0 ENTER
                    28: case (i)
                        0:msg_char="U";1:msg_char="S";2:msg_char="E";3:msg_char=" ";4:msg_char="S";5:msg_char="W";6:msg_char="1";7:msg_char=" ";8:msg_char="S";9:msg_char="W";10:msg_char="0";11:msg_char=" ";12:msg_char="A";13:msg_char="N";14:msg_char="D";15:msg_char=" ";16:msg_char="K";17:msg_char="E";18:msg_char="Y";19:msg_char="0";20:msg_char=" ";21:msg_char="E";22:msg_char="N";23:msg_char="T";24:msg_char="E";25:msg_char="R";
                        default: msg_char=" "; endcase
                    // WHICH NUMBER IS EVEN?
                    29: case (i)
                        0:msg_char="W";1:msg_char="H";2:msg_char="I";3:msg_char="C";4:msg_char="H";5:msg_char=" ";6:msg_char="N";7:msg_char="U";8:msg_char="M";9:msg_char="B";10:msg_char="E";11:msg_char="R";12:msg_char=" ";13:msg_char="I";14:msg_char="S";15:msg_char=" ";16:msg_char="E";17:msg_char="V";18:msg_char="E";19:msg_char="N";20:msg_char="?";
                        default: msg_char=" "; endcase
                    30: case (i) 0:msg_char="O";1:msg_char="P";2:msg_char="T";3:msg_char="1";4:msg_char=" ";5:msg_char="3"; default:msg_char=" "; endcase
                    31: case (i) 0:msg_char="O";1:msg_char="P";2:msg_char="T";3:msg_char="2";4:msg_char=" ";5:msg_char="7"; default:msg_char=" "; endcase
                    32: case (i) 0:msg_char="O";1:msg_char="P";2:msg_char="T";3:msg_char="3";4:msg_char=" ";5:msg_char="9"; default:msg_char=" "; endcase
                    33: case (i) 0:msg_char="O";1:msg_char="P";2:msg_char="T";3:msg_char="4";4:msg_char=" ";5:msg_char="5"; default:msg_char=" "; endcase
                    34: case (i) 0:msg_char="O";1:msg_char="P";2:msg_char="T";3:msg_char="5";4:msg_char=" ";5:msg_char="8"; default:msg_char=" "; endcase
                    35: case (i) 0:msg_char="O";1:msg_char="P";2:msg_char="T";3:msg_char="6";4:msg_char=" ";5:msg_char="1"; default:msg_char=" "; endcase
                    36: case (i) 0:msg_char="O";1:msg_char="P";2:msg_char="T";3:msg_char="7";4:msg_char=" ";5:msg_char="1";6:msg_char="1"; default:msg_char=" "; endcase
                    37: case (i) 0:msg_char="O";1:msg_char="P";2:msg_char="T";3:msg_char="8";4:msg_char=" ";5:msg_char="1";6:msg_char="3"; default:msg_char=" "; endcase
                    38: case (i) 0:msg_char="O";1:msg_char="P";2:msg_char="T";3:msg_char="9";4:msg_char=" ";5:msg_char="1";6:msg_char="5"; default:msg_char=" "; endcase
                    // SELECTED:
                    39: case (i)
                        0:msg_char="S";1:msg_char="E";2:msg_char="L";3:msg_char="E";4:msg_char="C";5:msg_char="T";6:msg_char="E";7:msg_char="D";8:msg_char=":";
                        default: msg_char=" "; endcase
                    // KEY3 LEFT KEY2 RIGHT KEY0 ENTER
                    40: case (i)
                        0:msg_char="K";1:msg_char="E";2:msg_char="Y";3:msg_char="3";4:msg_char=" ";5:msg_char="L";6:msg_char="E";7:msg_char="F";8:msg_char="T";9:msg_char=" ";
                        10:msg_char="K";11:msg_char="E";12:msg_char="Y";13:msg_char="2";14:msg_char=" ";15:msg_char="R";16:msg_char="I";17:msg_char="G";18:msg_char="H";19:msg_char="T";20:msg_char=" ";
                        21:msg_char="K";22:msg_char="E";23:msg_char="Y";24:msg_char="0";25:msg_char=" ";26:msg_char="E";27:msg_char="N";28:msg_char="T";29:msg_char="E";30:msg_char="R";
                        default: msg_char=" "; endcase
                    default: msg_char = 8'd32;
                endcase
            end
        end
    endfunction

    function automatic logic [7:0] font8x8;
        input logic [7:0] ch;
        input logic [2:0] row;
        begin
            font8x8 = 8'b00000000;
            case (ch)
                "A": case (row)
                    0: font8x8 = 8'b00111100; 1: font8x8 = 8'b01100110;
                    2: font8x8 = 8'b01100110; 3: font8x8 = 8'b01111110;
                    4: font8x8 = 8'b01100110; 5: font8x8 = 8'b01100110;
                    6: font8x8 = 8'b01100110; default: font8x8 = 8'b00000000;
                endcase

                "B": case (row)
                    0: font8x8 = 8'b01111100; 1: font8x8 = 8'b01100110;
                    2: font8x8 = 8'b01100110; 3: font8x8 = 8'b01111100;
                    4: font8x8 = 8'b01100110; 5: font8x8 = 8'b01100110;
                    6: font8x8 = 8'b01111100; default: font8x8 = 8'b00000000;
                endcase
                "C": case (row)
                    0: font8x8 = 8'b00111100; 1: font8x8 = 8'b01100110;
                    2: font8x8 = 8'b01100000; 3: font8x8 = 8'b01100000;
                    4: font8x8 = 8'b01100000; 5: font8x8 = 8'b01100110;
                    6: font8x8 = 8'b00111100; default: font8x8 = 8'b00000000;
                endcase
                "D": case (row)
                    0: font8x8 = 8'b01111000; 1: font8x8 = 8'b01101100;
                    2: font8x8 = 8'b01100110; 3: font8x8 = 8'b01100110;
                    4: font8x8 = 8'b01100110; 5: font8x8 = 8'b01101100;
                    6: font8x8 = 8'b01111000; default: font8x8 = 8'b00000000;
                endcase
                "E": case (row)
                    0: font8x8 = 8'b01111110; 1: font8x8 = 8'b01100000;
                    2: font8x8 = 8'b01100000; 3: font8x8 = 8'b01111100;
                    4: font8x8 = 8'b01100000; 5: font8x8 = 8'b01100000;
                    6: font8x8 = 8'b01111110; default: font8x8 = 8'b00000000;
                endcase
                "F": case (row)
                    0: font8x8 = 8'b01111110; 1: font8x8 = 8'b01100000;
                    2: font8x8 = 8'b01100000; 3: font8x8 = 8'b01111100;
                    4: font8x8 = 8'b01100000; 5: font8x8 = 8'b01100000;
                    6: font8x8 = 8'b01100000; default: font8x8 = 8'b00000000;
                endcase
                "G": case (row)
                    0: font8x8 = 8'b00111100; 1: font8x8 = 8'b01100110;
                    2: font8x8 = 8'b01100000; 3: font8x8 = 8'b01101110;
                    4: font8x8 = 8'b01100110; 5: font8x8 = 8'b01100110;
                    6: font8x8 = 8'b00111100; default: font8x8 = 8'b00000000;
                endcase

                "H": case (row)
                    0: font8x8 = 8'b01100110; 1: font8x8 = 8'b01100110;
                    2: font8x8 = 8'b01100110; 3: font8x8 = 8'b01111110;
                    4: font8x8 = 8'b01100110; 5: font8x8 = 8'b01100110;
                    6: font8x8 = 8'b01100110; default: font8x8 = 8'b00000000;
                endcase
                "I": case (row)
                    0: font8x8 = 8'b00111100; 1: font8x8 = 8'b00011000;
                    2: font8x8 = 8'b00011000; 3: font8x8 = 8'b00011000;
                    4: font8x8 = 8'b00011000; 5: font8x8 = 8'b00011000;
                    6: font8x8 = 8'b00111100; default: font8x8 = 8'b00000000;
                endcase
                "K": case (row)
                    0: font8x8 = 8'b01100110; 1: font8x8 = 8'b01101100;
                    2: font8x8 = 8'b01111000; 3: font8x8 = 8'b01110000;
                    4: font8x8 = 8'b01111000; 5: font8x8 = 8'b01101100;
                    6: font8x8 = 8'b01100110; default: font8x8 = 8'b00000000;
                endcase
                "L": case (row)
                    0: font8x8 = 8'b01100000; 1: font8x8 = 8'b01100000;
                    2: font8x8 = 8'b01100000; 3: font8x8 = 8'b01100000;
                    4: font8x8 = 8'b01100000; 5: font8x8 = 8'b01100000;
                    6: font8x8 = 8'b01111110; default: font8x8 = 8'b00000000;
                endcase
                "M": case (row)
                    0: font8x8 = 8'b01100011; 1: font8x8 = 8'b01110111;
                    2: font8x8 = 8'b01111111; 3: font8x8 = 8'b01101011;
                    4: font8x8 = 8'b01100011; 5: font8x8 = 8'b01100011;
                    6: font8x8 = 8'b01100011; default: font8x8 = 8'b00000000;
                endcase
                "N": case (row)
                    0: font8x8 = 8'b01100110; 1: font8x8 = 8'b01110110;
                    2: font8x8 = 8'b01111110; 3: font8x8 = 8'b01111110;
                    4: font8x8 = 8'b01101110; 5: font8x8 = 8'b01100110;
                    6: font8x8 = 8'b01100110; default: font8x8 = 8'b00000000;
                endcase
                "O": case (row)
                    0: font8x8 = 8'b00111100; 1: font8x8 = 8'b01100110;
                    2: font8x8 = 8'b01100110; 3: font8x8 = 8'b01100110;
                    4: font8x8 = 8'b01100110; 5: font8x8 = 8'b01100110;
                    6: font8x8 = 8'b00111100; default: font8x8 = 8'b00000000;
                endcase
                "P": case (row)
                    0: font8x8 = 8'b01111100; 1: font8x8 = 8'b01100110;
                    2: font8x8 = 8'b01100110; 3: font8x8 = 8'b01111100;
                    4: font8x8 = 8'b01100000; 5: font8x8 = 8'b01100000;
                    6: font8x8 = 8'b01100000; default: font8x8 = 8'b00000000;
                endcase

                "Q": case (row)
                    0: font8x8 = 8'b00111100; 1: font8x8 = 8'b01100110;
                    2: font8x8 = 8'b01100110; 3: font8x8 = 8'b01100110;
                    4: font8x8 = 8'b01101110; 5: font8x8 = 8'b00111100;
                    6: font8x8 = 8'b00000110; default: font8x8 = 8'b00000000;
                endcase
                "R": case (row)
                    0: font8x8 = 8'b01111100; 1: font8x8 = 8'b01100110;
                    2: font8x8 = 8'b01100110; 3: font8x8 = 8'b01111100;
                    4: font8x8 = 8'b01111000; 5: font8x8 = 8'b01101100;
                    6: font8x8 = 8'b01100110; default: font8x8 = 8'b00000000;
                endcase
                "S": case (row)
                    0: font8x8 = 8'b00111100; 1: font8x8 = 8'b01100110;
                    2: font8x8 = 8'b01100000; 3: font8x8 = 8'b00111100;
                    4: font8x8 = 8'b00000110; 5: font8x8 = 8'b01100110;
                    6: font8x8 = 8'b00111100; default: font8x8 = 8'b00000000;
                endcase
                "T": case (row)
                    0: font8x8 = 8'b01111110; 1: font8x8 = 8'b00011000;
                    2: font8x8 = 8'b00011000; 3: font8x8 = 8'b00011000;
                    4: font8x8 = 8'b00011000; 5: font8x8 = 8'b00011000;
                    6: font8x8 = 8'b00011000; default: font8x8 = 8'b00000000;
                endcase
                "U": case (row)
                    0: font8x8 = 8'b01100110; 1: font8x8 = 8'b01100110;
                    2: font8x8 = 8'b01100110; 3: font8x8 = 8'b01100110;
                    4: font8x8 = 8'b01100110; 5: font8x8 = 8'b01100110;
                    6: font8x8 = 8'b00111100; default: font8x8 = 8'b00000000;
                endcase
                "V": case (row)
                    0: font8x8 = 8'b01100110; 1: font8x8 = 8'b01100110;
                    2: font8x8 = 8'b01100110; 3: font8x8 = 8'b01100110;
                    4: font8x8 = 8'b01100110; 5: font8x8 = 8'b00111100;
                    6: font8x8 = 8'b00011000; default: font8x8 = 8'b00000000;
                endcase
                "W": case (row)
                    0: font8x8 = 8'b01100011; 1: font8x8 = 8'b01100011;
                    2: font8x8 = 8'b01100011; 3: font8x8 = 8'b01101011;
                    4: font8x8 = 8'b01111111; 5: font8x8 = 8'b01110111;
                    6: font8x8 = 8'b01100011; default: font8x8 = 8'b00000000;
                endcase
                "Y": case (row)
                    0: font8x8 = 8'b01100110; 1: font8x8 = 8'b01100110;
                    2: font8x8 = 8'b00111100; 3: font8x8 = 8'b00011000;
                    4: font8x8 = 8'b00011000; 5: font8x8 = 8'b00011000;
                    6: font8x8 = 8'b00011000; default: font8x8 = 8'b00000000;
                endcase
                "0": case (row)
                    0: font8x8 = 8'b00111100; 1: font8x8 = 8'b01100110;
                    2: font8x8 = 8'b01101110; 3: font8x8 = 8'b01110110;
                    4: font8x8 = 8'b01100110; 5: font8x8 = 8'b01100110;
                    6: font8x8 = 8'b00111100; default: font8x8 = 8'b00000000;
                endcase
                "1": case (row)
                    0: font8x8 = 8'b00011000; 1: font8x8 = 8'b00111000;
                    2: font8x8 = 8'b00011000; 3: font8x8 = 8'b00011000;
                    4: font8x8 = 8'b00011000; 5: font8x8 = 8'b00011000;
                    6: font8x8 = 8'b00111100; default: font8x8 = 8'b00000000;
                endcase
                "2": case (row)
                    0: font8x8 = 8'b00111100; 1: font8x8 = 8'b01100110;
                    2: font8x8 = 8'b00000110; 3: font8x8 = 8'b00001100;
                    4: font8x8 = 8'b00110000; 5: font8x8 = 8'b01100000;
                    6: font8x8 = 8'b01111110; default: font8x8 = 8'b00000000;
                endcase
                "3": case (row)
                    0: font8x8 = 8'b00111100; 1: font8x8 = 8'b01100110;
                    2: font8x8 = 8'b00000110; 3: font8x8 = 8'b00011100;
                    4: font8x8 = 8'b00000110; 5: font8x8 = 8'b01100110;
                    6: font8x8 = 8'b00111100; default: font8x8 = 8'b00000000;
                endcase

                "4": case (row)
                    0: font8x8 = 8'b00001100; 1: font8x8 = 8'b00011100;
                    2: font8x8 = 8'b00101100; 3: font8x8 = 8'b01001100;
                    4: font8x8 = 8'b01111110; 5: font8x8 = 8'b00001100;
                    6: font8x8 = 8'b00001100; default: font8x8 = 8'b00000000;
                endcase
                "5": case (row)
                    0: font8x8 = 8'b01111110; 1: font8x8 = 8'b01100000;
                    2: font8x8 = 8'b01111100; 3: font8x8 = 8'b00000110;
                    4: font8x8 = 8'b00000110; 5: font8x8 = 8'b01100110;
                    6: font8x8 = 8'b00111100; default: font8x8 = 8'b00000000;
                endcase
                "6": case (row)
                    0: font8x8 = 8'b00111100; 1: font8x8 = 8'b01100110;
                    2: font8x8 = 8'b01100000; 3: font8x8 = 8'b01111100;
                    4: font8x8 = 8'b01100110; 5: font8x8 = 8'b01100110;
                    6: font8x8 = 8'b00111100; default: font8x8 = 8'b00000000;
                endcase
                "7": case (row)
                    0: font8x8 = 8'b01111110; 1: font8x8 = 8'b00000110;
                    2: font8x8 = 8'b00001100; 3: font8x8 = 8'b00011000;
                    4: font8x8 = 8'b00110000; 5: font8x8 = 8'b00110000;
                    6: font8x8 = 8'b00110000; default: font8x8 = 8'b00000000;
                endcase
                "8": case (row)
                    0: font8x8 = 8'b00111100; 1: font8x8 = 8'b01100110;
                    2: font8x8 = 8'b01100110; 3: font8x8 = 8'b00111100;
                    4: font8x8 = 8'b01100110; 5: font8x8 = 8'b01100110;
                    6: font8x8 = 8'b00111100; default: font8x8 = 8'b00000000;
                endcase
                "9": case (row)
                    0: font8x8 = 8'b00111100; 1: font8x8 = 8'b01100110;
                    2: font8x8 = 8'b01100110; 3: font8x8 = 8'b00111110;
                    4: font8x8 = 8'b00000110; 5: font8x8 = 8'b01100110;
                    6: font8x8 = 8'b00111100; default: font8x8 = 8'b00000000;
                endcase
                ":": case (row)
                    1: font8x8 = 8'b00011000; 2: font8x8 = 8'b00011000;
                    5: font8x8 = 8'b00011000; 6: font8x8 = 8'b00011000;
                    default: font8x8 = 8'b00000000;
                endcase
                "?": case (row)
                    0: font8x8 = 8'b00111100; 1: font8x8 = 8'b01100110;
                    2: font8x8 = 8'b00000110; 3: font8x8 = 8'b00001100;
                    4: font8x8 = 8'b00011000; 6: font8x8 = 8'b00011000;
                    default: font8x8 = 8'b00000000;
                endcase
                default: font8x8 = 8'b00000000;
            endcase
        end
    endfunction

endmodule
