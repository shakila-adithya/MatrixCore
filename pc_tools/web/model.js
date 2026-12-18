// The network numbers for the web page, made from nn_model.json by generate_nn_artifacts.py.
const NN_MODEL = {
  "task": "Iris flower classification",
  "features": [
    {
      "name": "Sepal length",
      "unit": "cm",
      "min": 4.0,
      "max": 8.2,
      "mean": 5.864166666666667,
      "std": 0.8501760438612439
    },
    {
      "name": "Sepal width",
      "unit": "cm",
      "min": 1.7,
      "max": 4.7,
      "mean": 3.0508333333333337,
      "std": 0.4436582456000214
    },
    {
      "name": "Petal length",
      "unit": "cm",
      "min": 0.7,
      "max": 7.2,
      "mean": 3.7616666666666663,
      "std": 1.7862989360375516
    },
    {
      "name": "Petal width",
      "unit": "cm",
      "min": -0.2,
      "max": 2.8,
      "mean": 1.1991666666666667,
      "std": 0.7583420329171322
    }
  ],
  "classes": [
    "setosa",
    "versicolor",
    "virginica"
  ],
  "hidden_names": [
    "Neuron 1",
    "Neuron 2",
    "Neuron 3",
    "Neuron 4"
  ],
  "input_scale": 32,
  "layer1": {
    "weights": [
      [
        -19,
        19,
        -39,
        -45
      ],
      [
        -44,
        -15,
        0,
        -12
      ],
      [
        -15,
        -25,
        127,
        94
      ],
      [
        -24,
        25,
        -53,
        -49
      ]
    ],
    "bias": [
      168,
      631,
      -2707,
      176
    ],
    "shift": 7
  },
  "layer2": {
    "weights": [
      [
        60,
        -4,
        -53,
        70
      ],
      [
        -44,
        38,
        -98,
        -56
      ],
      [
        -14,
        -35,
        127,
        -14
      ]
    ],
    "bias": [
      -1184,
      2178,
      -993
    ]
  },
  "accuracy": {
    "test_size": 30,
    "float_test": 0.9667,
    "int8_test": 0.9667,
    "cross_validation_float": 0.96,
    "cross_validation_int8": 0.9533
  },
  "examples": [
    {
      "class": "setosa",
      "features": [
        5.0,
        3.4,
        1.5,
        0.2
      ]
    },
    {
      "class": "versicolor",
      "features": [
        5.9,
        2.8,
        4.3,
        1.3
      ]
    },
    {
      "class": "virginica",
      "features": [
        6.5,
        3.0,
        5.5,
        2.0
      ]
    }
  ]
};
