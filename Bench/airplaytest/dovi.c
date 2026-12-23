// A Dolby Vision clip with its per-picture metadata, which the ffmpeg command can't make:   dovi 5|8 OUT.mkv
//   P=/opt/homebrew/opt/ffmpeg; cc -o dovi Bench/airplaytest/dovi.c -I$P/include -L$P/lib -lavcodec -lavformat -lavutil
// Moving bars, 1280x720, 24 a second, 12 s. Profile 5: a full-range IPT picture with the usual matrices; profile 8: an HDR10 picture under it.
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/dovi_meta.h>
#include <libavutil/opt.h>
static void die(const char *w, int e) { fprintf(stderr, "%s: %s\n", w, av_err2str(e)); exit(1); }
int main(int c, char **v) {
    int p5 = v[1][0] == '5', r;
    AVFormatContext *o; avformat_alloc_output_context2(&o, NULL, NULL, v[2]);
    AVCodecContext *e = avcodec_alloc_context3(avcodec_find_encoder_by_name("libx265"));
    e->width = 1280; e->height = 720; e->pix_fmt = AV_PIX_FMT_YUV420P10LE; e->time_base = (AVRational){1, 24}; e->framerate = (AVRational){24, 1}; e->gop_size = 48;
    e->bit_rate = 4000000; e->rc_max_rate = 8000000; e->rc_buffer_size = 8000000; e->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
    e->color_range = p5 ? AVCOL_RANGE_JPEG : AVCOL_RANGE_MPEG; e->colorspace = p5 ? AVCOL_SPC_IPT_C2 : AVCOL_SPC_BT2020_NCL;
    e->color_trc = AVCOL_TRC_SMPTE2084; e->color_primaries = AVCOL_PRI_BT2020;
    size_t n; AVDOVIMetadata *m = av_dovi_metadata_alloc(&n);
    AVDOVIRpuDataHeader *h = av_dovi_get_header(m); AVDOVIDataMapping *k = av_dovi_get_mapping(m); AVDOVIColorMetadata *q = av_dovi_get_color(m);
    h->rpu_type = 2; h->rpu_format = 18; h->vdr_rpu_profile = p5 ? 0 : 1; h->coef_log2_denom = 23; h->vdr_rpu_normalized_idc = 1; h->bl_video_full_range_flag = p5;
    h->bl_bit_depth = 10; h->el_bit_depth = 10; h->vdr_bit_depth = 12; h->disable_residual_flag = 1;
    for (int i = 0; i < 3; i++) { k->curves[i].num_pivots = 2; k->curves[i].pivots[1] = 1023; k->curves[i].poly_order[0] = 1; k->curves[i].poly_coef[0][1] = 1 << 23; }
    k->nlq_method_idc = AV_DOVI_NLQ_NONE; k->num_x_partitions = k->num_y_partitions = 1;
    int a5[9] = {8192, 799, 1681, 8192, -933, 1091, 8192, 267, -5545}, a8[9] = {9574, 0, 13802, 9574, -1540, -5348, 9574, 17610, 0};
    int l5[9] = {17081, -349, -349, -349, 17081, -349, -349, -349, 17081}, l8[9] = {7222, 8771, 390, 2654, 12430, 1300, 0, 422, 15962};
    for (int i = 0; i < 9; i++) { q->ycc_to_rgb_matrix[i] = av_make_q(p5 ? a5[i] : a8[i], 8192); q->rgb_to_lms_matrix[i] = av_make_q(p5 ? l5[i] : l8[i], 16384); }
    q->ycc_to_rgb_offset[0] = p5 ? av_make_q(0, 1) : av_make_q(1, 16); q->ycc_to_rgb_offset[1] = q->ycc_to_rgb_offset[2] = av_make_q(1, 2);
    q->signal_eotf = 65535; q->signal_bit_depth = 12; q->signal_color_space = p5 ? 2 : 0; q->signal_full_range_flag = 1; q->source_min_pq = 7; q->source_max_pq = 3079; q->source_diagonal = 42;
    AVDictionary *d = NULL; av_dict_set(&d, "dolbyvision", "1", 0); av_dict_set(&d, "preset", "fast", 0); av_dict_set(&d, "x265-params", p5 ? "log-level=error:keyint=48:repeat-headers=1" : "log-level=error:keyint=48:repeat-headers=1:hdr10=1:master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,1):max-cll=1000,400", 0);
    AVFrame *f = av_frame_alloc(); f->width = 1280; f->height = 720; f->format = e->pix_fmt; f->color_range = e->color_range; f->colorspace = e->colorspace; f->color_trc = e->color_trc; f->color_primaries = e->color_primaries;
    av_frame_get_buffer(f, 0);
    if ((r = avcodec_open2(e, e->codec, &d)) < 0) die("encoder", r);
    AVStream *s = avformat_new_stream(o, NULL); avcodec_parameters_from_context(s->codecpar, e); s->time_base = e->time_base; s->avg_frame_rate = e->framerate;
    if ((r = avio_open(&o->pb, v[2], AVIO_FLAG_WRITE)) < 0 || (r = avformat_write_header(o, NULL)) < 0) die("file", r);
    AVPacket *p = av_packet_alloc();
    for (int i = 0; i <= 288; i++) {
        if (i < 288) {
            av_frame_make_writable(f);
            for (int y = 0; y < 720; y++) for (int x = 0; x < 1280; x++) ((uint16_t *)(f->data[0] + y * f->linesize[0]))[x] = 100 + (x / 40 % 16 * 30) + ((x + i * 4) % 1280 / 80 == y / 45 ? 200 : 0);
            for (int j = 1; j < 3; j++) for (int y = 0; y < 360; y++) for (int x = 0; x < 640; x++) ((uint16_t *)(f->data[j] + y * f->linesize[j]))[x] = 512 + (j == 1 ? x / 16 - 20 : y / 9 - 20);
            f->pts = i;
            av_frame_remove_side_data(f, AV_FRAME_DATA_DOVI_METADATA);
            AVFrameSideData *z = av_frame_new_side_data(f, AV_FRAME_DATA_DOVI_METADATA, n); memcpy(z->data, m, n);
        }
        if ((r = avcodec_send_frame(e, i < 288 ? f : NULL)) < 0) die("encode", r);
        while (avcodec_receive_packet(e, p) >= 0) { p->stream_index = 0; av_packet_rescale_ts(p, e->time_base, s->time_base); if ((r = av_interleaved_write_frame(o, p)) < 0) die("write", r); }
    }
    av_write_trailer(o); avio_close(o->pb); return 0;
}
