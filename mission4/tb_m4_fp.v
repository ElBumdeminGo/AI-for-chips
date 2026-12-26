`timescale 1ns/1ps
`default_nettype none

// m4_fp_test.py provides the cases and compiles this bench for both widths.
module tb_m4_fp #(parameter E = 8, F = 23);
    reg [E+F:0] a, b, expected;
    reg [1:0] op;
    reg [4:0] flags;
    wire [E+F:0] result;
    wire [4:0] exceptions;
    m4_fp #(.E(E), .F(F)) dut (
        .a(a), .b(b), .op(op), .result(result), .exceptions(exceptions)
    );
    integer fd, n, i, errors;
    initial begin
        errors = 0;
        fd = $fopen("fp.txt", "r");
        if (!fd || $fscanf(fd, "%d", n) != 1 || n < 1) begin
            $display("FAIL missing or empty fp.txt");
            $finish_and_return(1);
        end
        for (i = 0; i < n; i = i + 1) begin
            if ($fscanf(fd, "%h %h %h %h %h", op, a, b, expected, flags) != 5) begin
                $display("FAIL malformed vector %0d", i);
                $finish_and_return(1);
            end
            #1;
            if (result !== expected || exceptions !== flags) begin
                if (errors < 8)
                    $display("FAIL %0d op=%h a=%h b=%h got=%h/%b want=%h/%b",
                             i, op, a, b, result, exceptions, expected, flags);
                errors = errors + 1;
            end
        end
        $fclose(fd);
        if (errors) begin
            $display("FAIL %0d mismatches in %0d cases", errors, n);
            $finish_and_return(1);
        end
        $display("PASS binary%0d data and exception flags for %0d inputs", E+F+1, n);
        $finish;
    end
endmodule

`default_nettype wire
