module test #(
    parameter  int     MY_PARAMA = 10,
    parameter  int [2] MY_PARAMA = {1, 2, 2, 2, 2, 2},
    localparam int     TEST      = 123
) (
    input wire                     test,
    input logic                    test2,
    input logic        [2:0][12:0] aa,
    input logic        [1:0]       a,
    input logic        [2:0]       c,
    input logic signed [1:0]       b,
    input logic signed [1:0]       x    [1],
    input logic                    z    [2][2]
);

  parameter  int     MY_PARAMA = 10;
  parameter  int [2] MY_PARAMA = {1, 2, 2, 2, 2, 2};
  localparam int     TEST      = 123;
  logic        [1:0] a;
  logic        [2:0] c;
  logic signed [1:0] b;
  logic signed [1:0] x [1];
  logic              z [2][2];






endmodule



