// Table for the board panel: each measurement's range, its starting value and its 8-bit number. Made by generate_nn_artifacts.py.
`timescale 1ns/1ps

module panel_features_rom (
    input  wire [1:0]         feature,
    input  wire signed [8:0]  tenths,
    output reg  signed [7:0]  q,
    output wire [35:0]        range_min,
    output wire [35:0]        range_max,
    output wire [35:0]        defaults
);

    assign range_min = {9'sh1FE, 9'sh007, 9'sh011, 9'sh028};
    assign range_max = {9'sh01C, 9'sh048, 9'sh02F, 9'sh052};
    assign defaults  = {9'sh00D, 9'sh02B, 9'sh01C, 9'sh03B};

    always @* begin
        case (feature)
            2'd0: begin  // Sepal length
                case (tenths)
                9'h028: q = 8'hBA;
                9'h029: q = 8'hBE;
                9'h02A: q = 8'hC1;
                9'h02B: q = 8'hC5;
                9'h02C: q = 8'hC9;
                9'h02D: q = 8'hCD;
                9'h02E: q = 8'hD0;
                9'h02F: q = 8'hD4;
                9'h030: q = 8'hD8;
                9'h031: q = 8'hDC;
                9'h032: q = 8'hDF;
                9'h033: q = 8'hE3;
                9'h034: q = 8'hE7;
                9'h035: q = 8'hEB;
                9'h036: q = 8'hEF;
                9'h037: q = 8'hF2;
                9'h038: q = 8'hF6;
                9'h039: q = 8'hFA;
                9'h03A: q = 8'hFE;
                9'h03B: q = 8'h01;
                9'h03C: q = 8'h05;
                9'h03D: q = 8'h09;
                9'h03E: q = 8'h0D;
                9'h03F: q = 8'h10;
                9'h040: q = 8'h14;
                9'h041: q = 8'h18;
                9'h042: q = 8'h1C;
                9'h043: q = 8'h1F;
                9'h044: q = 8'h23;
                9'h045: q = 8'h27;
                9'h046: q = 8'h2B;
                9'h047: q = 8'h2F;
                9'h048: q = 8'h32;
                9'h049: q = 8'h36;
                9'h04A: q = 8'h3A;
                9'h04B: q = 8'h3E;
                9'h04C: q = 8'h41;
                9'h04D: q = 8'h45;
                9'h04E: q = 8'h49;
                9'h04F: q = 8'h4D;
                9'h050: q = 8'h50;
                9'h051: q = 8'h54;
                9'h052: q = 8'h58;
                    default: q = 8'h00;
                endcase
            end
            2'd1: begin  // Sepal width
                case (tenths)
                9'h011: q = 8'h9F;
                9'h012: q = 8'hA6;
                9'h013: q = 8'hAD;
                9'h014: q = 8'hB4;
                9'h015: q = 8'hBB;
                9'h016: q = 8'hC3;
                9'h017: q = 8'hCA;
                9'h018: q = 8'hD1;
                9'h019: q = 8'hD8;
                9'h01A: q = 8'hDF;
                9'h01B: q = 8'hE7;
                9'h01C: q = 8'hEE;
                9'h01D: q = 8'hF5;
                9'h01E: q = 8'hFC;
                9'h01F: q = 8'h04;
                9'h020: q = 8'h0B;
                9'h021: q = 8'h12;
                9'h022: q = 8'h19;
                9'h023: q = 8'h20;
                9'h024: q = 8'h28;
                9'h025: q = 8'h2F;
                9'h026: q = 8'h36;
                9'h027: q = 8'h3D;
                9'h028: q = 8'h44;
                9'h029: q = 8'h4C;
                9'h02A: q = 8'h53;
                9'h02B: q = 8'h5A;
                9'h02C: q = 8'h61;
                9'h02D: q = 8'h69;
                9'h02E: q = 8'h70;
                9'h02F: q = 8'h77;
                    default: q = 8'h00;
                endcase
            end
            2'd2: begin  // Petal length
                case (tenths)
                9'h007: q = 8'hC9;
                9'h008: q = 8'hCB;
                9'h009: q = 8'hCD;
                9'h00A: q = 8'hCF;
                9'h00B: q = 8'hD0;
                9'h00C: q = 8'hD2;
                9'h00D: q = 8'hD4;
                9'h00E: q = 8'hD6;
                9'h00F: q = 8'hD7;
                9'h010: q = 8'hD9;
                9'h011: q = 8'hDB;
                9'h012: q = 8'hDD;
                9'h013: q = 8'hDF;
                9'h014: q = 8'hE0;
                9'h015: q = 8'hE2;
                9'h016: q = 8'hE4;
                9'h017: q = 8'hE6;
                9'h018: q = 8'hE8;
                9'h019: q = 8'hE9;
                9'h01A: q = 8'hEB;
                9'h01B: q = 8'hED;
                9'h01C: q = 8'hEF;
                9'h01D: q = 8'hF1;
                9'h01E: q = 8'hF2;
                9'h01F: q = 8'hF4;
                9'h020: q = 8'hF6;
                9'h021: q = 8'hF8;
                9'h022: q = 8'hFA;
                9'h023: q = 8'hFB;
                9'h024: q = 8'hFD;
                9'h025: q = 8'hFF;
                9'h026: q = 8'h01;
                9'h027: q = 8'h02;
                9'h028: q = 8'h04;
                9'h029: q = 8'h06;
                9'h02A: q = 8'h08;
                9'h02B: q = 8'h0A;
                9'h02C: q = 8'h0B;
                9'h02D: q = 8'h0D;
                9'h02E: q = 8'h0F;
                9'h02F: q = 8'h11;
                9'h030: q = 8'h13;
                9'h031: q = 8'h14;
                9'h032: q = 8'h16;
                9'h033: q = 8'h18;
                9'h034: q = 8'h1A;
                9'h035: q = 8'h1C;
                9'h036: q = 8'h1D;
                9'h037: q = 8'h1F;
                9'h038: q = 8'h21;
                9'h039: q = 8'h23;
                9'h03A: q = 8'h25;
                9'h03B: q = 8'h26;
                9'h03C: q = 8'h28;
                9'h03D: q = 8'h2A;
                9'h03E: q = 8'h2C;
                9'h03F: q = 8'h2D;
                9'h040: q = 8'h2F;
                9'h041: q = 8'h31;
                9'h042: q = 8'h33;
                9'h043: q = 8'h35;
                9'h044: q = 8'h36;
                9'h045: q = 8'h38;
                9'h046: q = 8'h3A;
                9'h047: q = 8'h3C;
                9'h048: q = 8'h3E;
                    default: q = 8'h00;
                endcase
            end
            2'd3: begin  // Petal width
                case (tenths)
                9'h1FE: q = 8'hC5;
                9'h1FF: q = 8'hC9;
                9'h000: q = 8'hCD;
                9'h001: q = 8'hD2;
                9'h002: q = 8'hD6;
                9'h003: q = 8'hDA;
                9'h004: q = 8'hDE;
                9'h005: q = 8'hE2;
                9'h006: q = 8'hE7;
                9'h007: q = 8'hEB;
                9'h008: q = 8'hEF;
                9'h009: q = 8'hF3;
                9'h00A: q = 8'hF8;
                9'h00B: q = 8'hFC;
                9'h00C: q = 8'h00;
                9'h00D: q = 8'h04;
                9'h00E: q = 8'h08;
                9'h00F: q = 8'h0D;
                9'h010: q = 8'h11;
                9'h011: q = 8'h15;
                9'h012: q = 8'h19;
                9'h013: q = 8'h1E;
                9'h014: q = 8'h22;
                9'h015: q = 8'h26;
                9'h016: q = 8'h2A;
                9'h017: q = 8'h2E;
                9'h018: q = 8'h33;
                9'h019: q = 8'h37;
                9'h01A: q = 8'h3B;
                9'h01B: q = 8'h3F;
                9'h01C: q = 8'h44;
                    default: q = 8'h00;
                endcase
            end
        endcase
    end

endmodule
