// The weights the on-chip trainer must end up with (seeds ACE1 and 1234, 100 rounds), from the Python model. Made by generate_nn_artifacts.py.
`timescale 1ns/1ps

package trainer_vectors_pkg;

    localparam logic [15:0] SEED_A = 16'hACE1;
    localparam logic [15:0] SEED_B = 16'h1234;
    localparam int EPOCHS = 100;

    // seed A: the network after these epochs
    localparam int CHECKPOINT_COUNT = 4;
    function automatic logic [15:0] checkpoint_epoch(input int index);
        case (index)
            0: checkpoint_epoch = 16'h0001;
            1: checkpoint_epoch = 16'h0002;
            2: checkpoint_epoch = 16'h0005;
            3: checkpoint_epoch = 16'h0064;
            default: checkpoint_epoch = 16'hx;
        endcase
    endfunction
    function automatic logic [671:0] checkpoint_network(input int index);
        case (index)
            0: checkpoint_network = 672'h0000048E0000065C000005AEFFF1007E0079FFE9FFF30035006EFFC70016004C0006FFF200000022000001F600000352FFFFFD84005AFFA80075FFE000110033FFB9003D00140034FFE4FFA6FFABFF9BFF97FFE3;
            1: checkpoint_network = 672'h000005420000080000000660FFF500940078FFE2FFF4002E0075FFD00034003F0009001500000122000001CC0000046AFFFFFDA6005AFFA80078FFDD00150035FFC2003F00140034FFE4FFA6FFABFF9BFF97FFE3;
            2: checkpoint_network = 672'h000004300000091E00000282FFFA00B20076FFD4FFF000040080FFE0007800210006005000000472000000FA000005EC00000016004AFF980089FFCB0035003BFFDD004B00130033FFDEFFA9FFABFF99FF9AFFDB;
            3: checkpoint_network = 672'h00000C360000023800000E2EFFD5007EFFA6FFFE0006FF3B00F1FFFA00450037FF83000500001B64FFFFFBCA000025A800001BA8003FFF720057FF9F01970181FF70FFFD00BE005FFFB1002AFFA4FF87FF9AFFC7;
            default: checkpoint_network = 672'hx;
        endcase
    endfunction

    // final network and hits (0 = seed A, 1 = seed B)
    function automatic logic [671:0] final_network(input int index);
        case (index)
            0: final_network = 672'h00000C360000023800000E2EFFD5007EFFA6FFFE0006FF3B00F1FFFA00450037FF83000500001B64FFFFFBCA000025A800001BA8003FFF720057FF9F01970181FF70FFFD00BE005FFFB1002AFFA4FF87FF9AFFC7;
            1: final_network = 672'hFFFFF2C000002B96FFFFFB540031FFC400A7008CFF820012FF53FFA10077FFD60000003C0000109200000242FFFFFA2A000010A0FF72FF200041FFECFFC7FFD30041FFED01270087FFDBFFE7FFCB0077FFF6FFE0;
            default: final_network = 672'hx;
        endcase
    endfunction
    function automatic logic [7:0] final_train_hits(input int index);
        case (index)
            0: final_train_hits = 8'h75;
            1: final_train_hits = 8'h75;
            default: final_train_hits = 8'hx;
        endcase
    endfunction
    function automatic logic [7:0] final_test_hits(input int index);
        case (index)
            0: final_test_hits = 8'h1D;
            1: final_test_hits = 8'h1E;
            default: final_test_hits = 8'hx;
        endcase
    endfunction

    // classify these flowers with seed A's final network
    localparam int CLASSIFY_COUNT = 9;
    localparam int NEW_SAMPLE_CLASSIFY_INDEX = 8;
    function automatic logic [31:0] classify_input(input int index);
        case (index)
            0: classify_input = 32'hD6D704D0;
            1: classify_input = 32'hD6D40BC9;
            2: classify_input = 32'h0802E7E7;
            3: classify_input = 32'h0408E7F6;
            4: classify_input = 32'h3318EEFE;
            5: classify_input = 32'h49F61BF0;
            6: classify_input = 32'h50ECE091;
            7: classify_input = 32'h01E34138;
            8: classify_input = 32'h080FEE09;
            default: classify_input = 32'hx;
        endcase
    endfunction
    function automatic logic [95:0] classify_scores(input int index);
        case (index)
            0: classify_scores = 96'h000001BF000001F000001F78;
            1: classify_scores = 96'h000000920000021A0000215B;
            2: classify_scores = 96'h000002D100001AFE0000052E;
            3: classify_scores = 96'h0000054F00001A730000020E;
            4: classify_scores = 96'h000025E5FFFFF7BA000002E8;
            5: classify_scores = 96'h00000DEC00000DEC00000BC6;
            6: classify_scores = 96'h0000178FFFFFF9510000178F;
            7: classify_scores = 96'hFFFFFF2E0000124400001244;
            8: classify_scores = 96'h00000AAF00001721FFFFFF0A;
            default: classify_scores = 96'hx;
        endcase
    endfunction
    function automatic logic [7:0] classify_class(input int index);
        case (index)
            0: classify_class = 8'h00;
            1: classify_class = 8'h00;
            2: classify_class = 8'h01;
            3: classify_class = 8'h01;
            4: classify_class = 8'h02;
            5: classify_class = 8'h01;
            6: classify_class = 8'h00;
            7: classify_class = 8'h00;
            8: classify_class = 8'h01;
            default: classify_class = 8'hx;
        endcase
    endfunction

endpackage
