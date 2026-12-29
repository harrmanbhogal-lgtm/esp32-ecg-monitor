#ifndef ECG_COEFFS_H
#define ECG_COEFFS_H
/* ECG filter, fs = 250 Hz.  CMSIS order {b0,b1,b2,-a1,-a2} per stage. */
#define ECG_NUM_STAGES 3
static const float ecg_coeffs[15] = {
    +3.774178658e-01f, +0.000000000e+00f, -3.774178658e-01f, +1.982234750e+00f, -9.823948463e-01f,
    +3.774178658e-01f, +0.000000000e+00f, -3.774178658e-01f, +6.856000535e-01f, -2.606960323e-01f,
    +9.823627701e-01f, -6.071335812e-01f, +9.823627701e-01f, +6.071335812e-01f, -9.647255402e-01f,
};
#endif
