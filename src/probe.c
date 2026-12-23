#include "android_abi.h"

typedef struct AAudioStream AAudioStream;
typedef struct AAudioStreamBuilder AAudioStreamBuilder;
typedef int (*DataCallback)(AAudioStream *, void *, void *, int);

extern int AAudio_createStreamBuilder(AAudioStreamBuilder **);
extern void AAudioStreamBuilder_setDirection(AAudioStreamBuilder *, int);
extern void AAudioStreamBuilder_setPerformanceMode(AAudioStreamBuilder *, int);
extern void AAudioStreamBuilder_setSharingMode(AAudioStreamBuilder *, int);
extern void AAudioStreamBuilder_setFormat(AAudioStreamBuilder *, int);
extern void AAudioStreamBuilder_setChannelCount(AAudioStreamBuilder *, int);
extern void AAudioStreamBuilder_setUsage(AAudioStreamBuilder *, int);
extern void AAudioStreamBuilder_setSampleRate(AAudioStreamBuilder *, int);
extern void AAudioStreamBuilder_setFramesPerDataCallback(AAudioStreamBuilder *, int);
extern void AAudioStreamBuilder_setDataCallback(AAudioStreamBuilder *, DataCallback, void *);
extern int AAudioStreamBuilder_openStream(AAudioStreamBuilder *, AAudioStream **);
extern int AAudioStreamBuilder_delete(AAudioStreamBuilder *);
extern int AAudioStream_getSampleRate(AAudioStream *);
extern int AAudioStream_getChannelCount(AAudioStream *);
extern int AAudioStream_getFormat(AAudioStream *);
extern int AAudioStream_getFramesPerBurst(AAudioStream *);
extern int AAudioStream_getBufferCapacityInFrames(AAudioStream *);
extern int AAudioStream_getBufferSizeInFrames(AAudioStream *);
extern int AAudioStream_getPerformanceMode(AAudioStream *);
extern int AAudioStream_getSharingMode(AAudioStream *);
extern int AAudioStream_getTimestamp(AAudioStream *, int, int64_t *, int64_t *);
extern int AAudioStream_getXRunCount(AAudioStream *);
extern int AAudioStream_requestStart(AAudioStream *);
extern int AAudioStream_requestStop(AAudioStream *);
extern int AAudioStream_close(AAudioStream *);

static int silence(AAudioStream *stream, void *context, void *data, int count) {
    (void)stream;
    (void)context;
    memset(data, 0, (size_t)count * 4);
    return 0;
}

int main(int argc, char **argv, char **envp) {
    (void)envp;
    const int rate = argc > 1 ? atoi(argv[1]) : 44100;
    const int duration = argc > 2 ? atoi(argv[2]) : 25;
    if (rate < 43439 || rate > 44761 || duration < 15 || duration > 45) return 2;
    printf("PROBE_VERSION=2 REQUESTED_HZ=%d DURATION_S=%d CALLBACK_FRAMES=882\n",
           rate, duration);

    AAudioStreamBuilder *builder = 0;
    AAudioStream *stream = 0;
    int result = AAudio_createStreamBuilder(&builder);
    if (result) {
        printf("Builder error %d\n", result);
        return 1;
    }
    AAudioStreamBuilder_setDirection(builder, 0);
    AAudioStreamBuilder_setPerformanceMode(builder, 12);
    AAudioStreamBuilder_setSharingMode(builder, 1);
    AAudioStreamBuilder_setFormat(builder, 1);
    AAudioStreamBuilder_setChannelCount(builder, 2);
    AAudioStreamBuilder_setUsage(builder, 1);
    AAudioStreamBuilder_setSampleRate(builder, rate);
    AAudioStreamBuilder_setFramesPerDataCallback(builder, 882);
    AAudioStreamBuilder_setDataCallback(builder, silence, 0);
    result = AAudioStreamBuilder_openStream(builder, &stream);
    AAudioStreamBuilder_delete(builder);
    if (result) {
        printf("Open error %d\n", result);
        return 1;
    }
    int actual_rate = AAudioStream_getSampleRate(stream);
    int channels = AAudioStream_getChannelCount(stream);
    int format = AAudioStream_getFormat(stream);
    int sharing = AAudioStream_getSharingMode(stream);
    printf("STREAM rate=%d channels=%d format=%d sharing=%d performance=%d burst=%d capacity=%d buffer=%d\n",
           actual_rate, channels, format, sharing,
           AAudioStream_getPerformanceMode(stream), AAudioStream_getFramesPerBurst(stream),
           AAudioStream_getBufferCapacityInFrames(stream), AAudioStream_getBufferSizeInFrames(stream));
    int supported = actual_rate == rate && channels == 2 && format == 1 && sharing == 1;
    if (!supported || AAudioStream_requestStart(stream)) {
        AAudioStream_close(stream);
        return 1;
    }
    printf("STARTED rate=%d performance=%d\n", rate,
           AAudioStream_getPerformanceMode(stream));
    fflush(0);

    /* Regress played source frames against monotonic hardware timestamps.
     * Ignore the first three seconds while the stream starts.
     */
    double sx = 0, sy = 0, sxx = 0, sxy = 0;
    int count = 0;
    int64_t time_origin = 0, frame_origin = 0, previous_time = -1;
    for (int i = 0; i < duration; ++i) {
        Timespec wait = {1, 0};
        nanosleep(&wait, 0);
        int64_t frame = 0, timestamp = 0;
        if (i < 3) continue;
        int error = AAudioStream_getTimestamp(stream, 1, &frame, &timestamp);
        if (error || timestamp <= previous_time) {
            printf("SKIP second=%d timestamp_result=%d timestamp_ns=%lld\n",
                   i + 1, error, (long long)timestamp);
            fflush(0);
            continue;
        }
        previous_time = timestamp;
        if (!count) {
            time_origin = timestamp;
            frame_origin = frame;
        }
        double x = (timestamp - time_origin) * 1e-9;
        double y = (double)(frame - frame_origin);
        sx += x; sy += y; sxx += x*x; sxy += x*y; ++count;
        printf("SAMPLE second=%d frame=%lld timestamp_ns=%lld delta_frames=%lld delta_ns=%lld\n",
               i + 1, (long long)frame, (long long)timestamp,
               (long long)(frame - frame_origin), (long long)(timestamp - time_origin));
        fflush(0);
    }
    int xruns = AAudioStream_getXRunCount(stream);
    AAudioStream_requestStop(stream);
    AAudioStream_close(stream);
    double denominator = count*sxx - sx*sx;
    if (count < 12 || denominator <= 0 || xruns != 0) {
        printf("Measurement failed: samples=%d xruns=%d\n", count, xruns);
        return 1;
    }
    double measured = (count*sxy - sx*sy) / denominator;
    printf("MEASURED_HZ=%.4f SAMPLES=%d XRUNS=%d\n", measured, count, xruns);
    return measured > 40000 && measured < 50000 ? 0 : 1;
}
