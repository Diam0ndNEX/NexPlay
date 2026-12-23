// Plays a game with NexPlay's libretro frontend (NexRetro.c) without a screen: play <core> <RPG_RT.ldb> <frames> <out.ppm>
#include "NexRetro.h"
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

int main(int count, char **args) {
    static uint32_t picture[2000000];
    static int16_t sound[8192];
    char error[512] = "";
    if (count < 5) return 2;
    if (!nexretro_open(args[1], error, sizeof(error))) { printf("open: %s\n", error); return 1; }
    if (!nexretro_load_game(args[2], "/tmp", "/tmp", error, sizeof(error))) { printf("load: %s\n", error); return 1; }
    int frames = atoi(args[3]);
    long loud = 0;
    for (int i = 0; i < frames && !nexretro_finished(); i++) {
        if (i % 200 == 199) nexretro_set_button(8, true);   // A
        if (i % 200 == 9) nexretro_set_button(8, false);
        nexretro_run();
        size_t got = nexretro_read_audio(sound, 2048);
        for (size_t s = 0; s < got * 2; s++) if (sound[s] > 200 || sound[s] < -200) loud++;
        usleep(4000);
    }
    unsigned width = 0, height = 0;
    if (!nexretro_copy_frame(picture, 2000000, &width, &height)) { printf("no picture\n"); return 1; }
    unsigned colours = 0;
    for (unsigned i = 1; i < width * height; i++) if (picture[i] != picture[i - 1]) colours++;
    FILE *out = fopen(args[4], "wb");
    fprintf(out, "P6 %u %u 255\n", width, height);
    for (unsigned i = 0; i < width * height; i++) { fputc(picture[i] >> 16, out); fputc(picture[i] >> 8, out); fputc(picture[i], out); }
    fclose(out);
    printf("%s: %ux%u, %u changes of colour, %ld loud samples%s\n", nexretro_core_name(), width, height, colours, loud, nexretro_finished() ? ", quit in the game" : "");
    nexretro_unload();
    return colours > 500 ? 0 : 1;   // black or one colour = not running
}
